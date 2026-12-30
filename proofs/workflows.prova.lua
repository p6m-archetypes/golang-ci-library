--- Proofs for the workflows golang-ci-library renders (docs/design/workflows.md).
---
--- Each test reads a render of THIS checkout (archetype.lua renders the library standalone), so a
--- change is checked before the library's `v1` tag moves to every Go service archetype.

local D = "docs/design/workflows.md#"
local BUILD, PROMOTE = ".github/workflows/build.yaml", ".github/workflows/promote.yaml"
local WORKFLOWS = { BUILD, PROMOTE }

-- What each job calls, in order (docs/design/workflows.md#actions-called).
local CALLS = {
  [BUILD] = {
    build = {
      "actions/checkout@v5",
      "p6m-actions/golang-setup@v1",
      "p6m-actions/golang-cut-tag@v1",
      "p6m-actions/golang-build@v1",
    },
    platforms = {},
    image = {
      "actions/checkout@v5",
      "docker/setup-buildx-action@v4",
      "docker/login-action@v4",
      "docker/build-push-action@v7",
      "actions/upload-artifact@v6",
    },
    publish = {
      "actions/download-artifact@v7",
      "docker/login-action@v4",
      "ncipollo/release-action@v1",
      "p6m-actions/platform-application-manifest-dispatch@v1",
    },
  },
  [PROMOTE] = {
    promote = { "p6m-actions/release-promote-to-environment@v1" },
  },
}

local rendered = prova.fixture("golang-ci:render", Scope.File, function(ctx)
  return archetect.render{
    source = ".",
    answers = { ["project-name"] = "example-service" },
    defaults = true,
    destination = ctx:tempdir("golang-ci-render"),
  }
end)

local function workflow(t, rel)
  return yaml.decode(fs.read(t:use(rendered).path .. "/" .. rel))
end

-- Every step that calls an action, across both workflows: { file, job, uses, with }.
local function steps(root)
  local out = {}
  for _, rel in ipairs(WORKFLOWS) do
    local wf = yaml.decode(fs.read(root .. "/" .. rel))
    for job_name, job in pairs(wf.jobs or {}) do
      for _, step in ipairs(job.steps or {}) do
        if step.uses then
          out[#out + 1] = { file = rel, job = job_name, uses = step.uses, with = step.with or {} }
        end
      end
    end
  end
  table.sort(out, function(a, b) return a.file .. a.job .. a.uses < b.file .. b.job .. b.uses end)
  return out
end

-- The one step in a job that calls `uses`; fails the test when there isn't exactly one.
local function step_using(t, job, uses)
  local found = {}
  for _, step in ipairs(job.steps or {}) do
    if step.uses == uses then found[#found + 1] = step end
  end
  t:expect(#found, "steps calling " .. uses):equals(1)
  return found[1] or {}
end

local function step_named(t, job, name)
  for _, step in ipairs(job.steps or {}) do
    if step.name == name then return step end
  end
  t:expect(nil, "a step named `" .. name .. "`"):never():is_nil()
  return {}
end

local function sorted_keys(tbl)
  local keys = {}
  for k in pairs(tbl or {}) do keys[#keys + 1] = tostring(k) end
  table.sort(keys)
  return keys
end

prova.test("renders exactly the build and promote workflows", { covers = { D .. "renders-two-workflows" } },
  function(t)
    local root = t:use(rendered).path
    local files = {}
    for _, p in ipairs(fs.glob(root, "**/*")) do
      -- The glob matches directories too; only a file reads.
      if pcall(fs.read, p) then files[#files + 1] = p:sub(#root + 2) end
    end
    table.sort(files)
    t:expect(files):equals(WORKFLOWS)

    for _, rel in ipairs(WORKFLOWS) do
      local text = fs.read(root .. "/" .. rel)
      -- Each name is matched to the end of its line, so a suffixed name doesn't pass as a prefix.
      t:expect(text, rel .. " IMAGE_NAME"):contains("IMAGE_NAME: example-service\n")
      t:expect(text, rel .. " APPLICATION_NAME"):contains("APPLICATION_NAME: example-service\n")
      t:expect(text, rel .. " has no surviving template marker"):never():contains("{%")
      t:expect(text, rel .. " has no surviving raw marker"):never():contains("endraw")
      t:expect(text, rel .. " has no surviving variable marker"):never():contains("{{ project")
    end
  end)

prova.test("the build runs on main pushes, pull requests and a versioned dispatch", {
  covers = { D .. "build-triggers" },
}, function(t)
  local on = workflow(t, BUILD).on
  t:expect(sorted_keys(on), "build.yaml triggers"):equals({ "pull_request", "push", "workflow_dispatch" })
  t:expect(on.push):equals({ branches = { "main" } })
  t:expect(type(on.pull_request) == "table" and next(on.pull_request) == nil, "pull_request has no filter"):is_true()
  local inputs = on.workflow_dispatch.inputs or {}
  t:expect(sorted_keys(inputs), "dispatch inputs"):equals({ "version-level" })
  local level = inputs["version-level"]
  t:expect(level.type):equals("choice")
  t:expect(level.required):equals(false)
  t:expect(level.default):equals("patch")
  t:expect(level.options):equals({ "patch", "minor", "major" })
end)

prova.test("promotion is a manual dispatch to stg or prd", { covers = { D .. "promote-trigger" } }, function(t)
  local wf = workflow(t, PROMOTE)
  t:expect(sorted_keys(wf.on), "promote.yaml triggers"):equals({ "workflow_dispatch" })
  local inputs = wf.on.workflow_dispatch.inputs
  t:expect(sorted_keys(inputs), "dispatch inputs"):equals({ "environment", "tag" })
  t:expect(inputs.environment):matches({ type = "choice", required = true, options = { "stg", "prd" } })
  t:expect(#inputs.environment.options, "environment options"):equals(2)
  t:expect(inputs.tag):matches({ type = "string", required = true })
  t:expect(sorted_keys(wf.jobs), "promote.yaml jobs"):equals({ "promote" })
  t:expect(wf.jobs.promote.environment):equals("${{ inputs.environment }}")
end)

prova.test("each workflow grants exactly its permissions, at the workflow level", {
  covers = { D .. "workflow-permissions" },
}, function(t)
  local build, promote = workflow(t, BUILD), workflow(t, PROMOTE)
  t:expect(build.permissions, "build.yaml"):equals({ contents = "write", ["id-token"] = "write" })
  t:expect(promote.permissions, "promote.yaml"):equals({ contents = "write" })
  for rel, wf in pairs({ [BUILD] = build, [PROMOTE] = promote }) do
    for name, job in pairs(wf.jobs) do
      t:expect(job.permissions, rel .. " job " .. name .. " sets no permissions"):is_nil()
    end
  end
end)

prova.test("the build's four jobs, and a release tail only on main", { covers = { D .. "build-jobs" } },
  function(t)
    local jobs = workflow(t, BUILD).jobs
    local MAIN = "github.ref_name == 'main'"
    t:expect(sorted_keys(jobs), "build.yaml jobs"):equals({ "build", "image", "platforms", "publish" })
    t:expect(jobs.build.needs, "build needs nothing"):is_nil()
    t:expect(jobs.platforms.needs, "platforms needs nothing"):is_nil()
    t:expect(jobs.image.needs):equals({ "build", "platforms" })
    t:expect(jobs.publish.needs):equals({ "build", "image" })

    t:expect(jobs.image["runs-on"]):equals("${{ matrix.runner }}")
    t:expect(jobs.image.strategy["fail-fast"]):equals(false)
    t:expect(jobs.image.strategy.matrix):equals({ include = "${{ fromJSON(needs.platforms.outputs.matrix) }}" })

    t:expect(jobs.publish["if"], "publish runs only on main"):equals(MAIN)
    for _, gate in ipairs({
      { jobs.build, "Cut Version" },
      { jobs.image, "Login to Artifactory Container Registry" },
      { jobs.image, "Export digest" },
      { jobs.image, "Upload digest" },
    }) do
      t:expect(step_named(t, gate[1], gate[2])["if"], gate[2] .. " runs only on main"):equals(MAIN)
    end
    local push = step_named(t, jobs.image, "Build and push by digest")
    t:expect(push.with.outputs, "the image pushes only on main"):contains(",push=${{ github.ref_name == 'main' }}")
    t:expect(push["if"], "the image builds on every run"):is_nil()
  end)

prova.test("each job calls exactly its actions, in order", { covers = { D .. "actions-called" } }, function(t)
  for rel, want in pairs(CALLS) do
    local jobs = workflow(t, rel).jobs
    t:expect(sorted_keys(jobs), rel .. " jobs"):equals(sorted_keys(want))
    for name, uses in pairs(want) do
      local got = {}
      for _, step in ipairs((jobs[name] or {}).steps or {}) do
        if step.uses then got[#got + 1] = step.uses end
      end
      t:expect(got, rel .. " job " .. name):equals(uses)
    end
  end

  local build = workflow(t, BUILD).jobs.build
  t:expect(step_using(t, build, "actions/checkout@v5").with, "the build checkout"):equals({ ["fetch-depth"] = 0 })
  t:expect(step_using(t, build, "p6m-actions/golang-cut-tag@v1").with, "the version cut")
    :equals({ ["version-level"] = "${{ inputs.version-level || 'patch' }}" })
  t:expect(step_using(t, build, "p6m-actions/golang-setup@v1").with, "golang-setup takes no input"):is_nil()
  t:expect(step_using(t, build, "p6m-actions/golang-build@v1").with, "golang-build takes no input"):is_nil()
end)

prova.test("every action is pinned to a major-version tag", { covers = { D .. "actions-on-major-tags" } },
  function(t)
    local all = steps(t:use(rendered).path)
    t:expect(#all > 0, "the workflows call actions"):is_true()
    for _, s in ipairs(all) do
      t:expect(s.uses, s.file .. " " .. s.job):matches("^[%w_.-]+/[%w_.-]+@v%d+$")
    end
  end)

prova.test("every action tag exists and an unauthenticated client can read it", {
  covers = { D .. "actions-resolve" },
}, function(t)
  local seen = {}
  for _, s in ipairs(steps(t:use(rendered).path)) do
    if not seen[s.uses] then
      seen[s.uses] = true
      local repo, ref = s.uses:match("^([^@]+)@(.+)$")
      -- The smart-HTTP ref advertisement git itself reads, fetched with no credentials.
      local res = http.get("https://github.com/" .. repo .. ".git/info/refs?service=git-upload-pack")
      t:expect(res.status, s.uses .. " is readable without credentials"):equals(200)
      t:expect(res.body, s.uses .. " has the tag"):contains(" refs/tags/" .. ref .. "\n")
    end
  end
end)

prova.test("GitHub's own actions are on their Node 24 majors", { covers = { D .. "node24-majors" } },
  function(t)
    local floor = { ["actions/checkout"] = 5, ["actions/upload-artifact"] = 6, ["actions/download-artifact"] = 7 }
    local seen = {}
    for _, s in ipairs(steps(t:use(rendered).path)) do
      local name, major = s.uses:match("^([^@]+)@v(%d+)$")
      if name and floor[name] then
        seen[name] = true
        t:expect(tonumber(major) >= floor[name], s.uses .. " is at least v" .. floor[name]):is_true()
      end
    end
    for name in pairs(floor) do t:expect(seen[name], name .. " is called"):is_true() end
  end)

-- An action's declared inputs at a tag, read from its action.yml (or action.yaml) on GitHub.
local manifests = {}
local function action_inputs(uses)
  if manifests[uses] then return manifests[uses] end
  local repo, ref = uses:match("^([^@]+)@(.+)$")
  for _, name in ipairs({ "action.yml", "action.yaml" }) do
    local res = http.get("https://raw.githubusercontent.com/" .. repo .. "/" .. ref .. "/" .. name)
    if res.status == 200 then
      manifests[uses] = (yaml.decode(res.body) or {}).inputs or {}
      return manifests[uses]
    end
  end
  error("no action.yml for " .. uses, 0)
end

prova.test("every input passed is one the action declares, and every required one is passed", {
  covers = { D .. "inputs-match-actions" },
}, function(t)
  for _, s in ipairs(steps(t:use(rendered).path)) do
    local declared = action_inputs(s.uses)
    local where = s.file .. " " .. s.job .. " " .. s.uses
    for key in pairs(s.with) do
      t:expect(declared[key] ~= nil, where .. " declares input `" .. key .. "`"):is_true()
    end
    for key, spec in pairs(declared) do
      if type(spec) == "table" and spec.required == true and spec.default == nil then
        t:expect(s.with[key] ~= nil, where .. " is passed required input `" .. key .. "`"):is_true()
      end
    end
  end
end)

prova.test("both workflows pass actionlint, shellcheck's one word-splitting note aside", {
  covers = { D .. "actionlint-clean" }, requires = { "docker" },
}, function(t)
  local root = t:use(rendered).path
  -- actionlint 1.7.7 in its own image, which carries shellcheck, pinned to its digest. Paths are
  -- passed explicitly: the render is not a git repository, so actionlint can't discover them.
  -- The image runs as its own `guest` user, and Prova's tempdir is owner-only (0700), so the
  -- container runs as this user instead, or it can't read the render on a Linux runner.
  local id = shell.run({ "id", "-u" }).stdout:gsub("%s+", "") .. ":" .. shell.run({ "id", "-g" }).stdout:gsub("%s+", "")
  local r = shell.run({ "docker", "run", "--rm", "--user", id, "-v", root .. ":/repo", "-w", "/repo",
    "rhysd/actionlint@sha256:887a259a5a534f3c4f36cb02dca341673c6089431057242cdc931e9f133147e9",
    "-format", "{{json .}}", BUILD, PROMOTE })
  -- stderr carries docker's pull progress on a fresh runner, so it is context, not a verdict. A
  -- docker failure prints no JSON and exits non-zero, which the exit check below catches.
  local errors = json.decode(r.stdout ~= "" and r.stdout or "[]")

  -- The one finding the claim allows: SC2086 on the manifest step's `run:`, at the line that
  -- passes the unquoted ${SOURCES}.
  local run_line
  local n = 0
  for line in (fs.read(root .. "/" .. BUILD) .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    if line:find("name: Assemble the multi-arch manifest", 1, true) then run_line = n + 2 end
  end
  local report = r.stdout .. r.stderr
  t:expect(#errors, "one finding: " .. report):equals(1)
  for _, e in ipairs(errors) do
    t:expect(e.filepath, report):equals(BUILD)
    t:expect(e.line, report):equals(run_line)
    t:expect(e.message, report):contains("SC2086:info:4:")
  end
  t:expect(r.code, "actionlint exits 1 on that finding alone"):equals(#errors == 0 and 0 or 1)
end)

-- A rendered step's `run:` script with every `${{ }}` expression replaced by `value`.
local function script_of(t, job, id, value)
  local script
  for _, step in ipairs(job.steps or {}) do
    if step.id == id then script = step.run end
  end
  t:expect(script, "a step with id `" .. id .. "`"):never():is_nil()
  local replaced = (script or ""):gsub("%${{[^}]*}}", function() return value end)
  return replaced
end

-- Runs a script as the runner does (bash -eo pipefail) in its own directory.
local function run_script(t, label, script, env)
  local dir = t:tempdir(label)
  fs.write(dir .. "/step.sh", script)
  fs.write(dir .. "/output", "")
  env = env or {}
  env.GITHUB_OUTPUT = dir .. "/output"
  env.PATH = env.PATH or os.getenv("PATH")
  local r = shell.run({ "bash", "--noprofile", "--norc", "-eo", "pipefail", dir .. "/step.sh" }, { env = env })
  return r, fs.read(dir .. "/output"), dir
end

prova.test("the platform matrix maps each platform to its native runner, and nothing to QEMU", {
  covers = { D .. "native-platforms" },
}, function(t)
  t:expect(shell.run({ "sh", "-c", "command -v jq" }).code, "jq on PATH (the runner image has it)"):equals(0)
  local wf = workflow(t, BUILD)
  local raw = nil
  for _, step in ipairs(wf.jobs.platforms.steps) do
    if step.id == "resolve" then raw = step.run end
  end
  t:expect(raw, "the resolve step"):contains("${{ vars.P6M_IMAGE_PLATFORMS || 'linux/amd64,linux/arm64' }}")
  t:expect(wf.jobs.platforms.outputs.matrix):equals("${{ steps.resolve.outputs.matrix }}")

  local function resolve(value, label)
    local r, out = run_script(t, label, script_of(t, wf.jobs.platforms, "resolve", value))
    local matrix = out:match("matrix=([^\n]*)")
    return r, matrix and json.decode(matrix)
  end

  local r, both = resolve("linux/amd64,linux/arm64", "default")
  t:expect(r.code, r.stdout .. r.stderr):equals(0)
  t:expect(both):equals({
    { platform = "linux/amd64", arch = "amd64", runner = "ubuntu-latest" },
    { platform = "linux/arm64", arch = "arm64", runner = "ubuntu-24.04-arm" },
  })
  local _, amd = resolve("linux/amd64", "amd64")
  t:expect(amd):equals({ { platform = "linux/amd64", arch = "amd64", runner = "ubuntu-latest" } })
  local _, arm = resolve(" linux/arm64 ", "spaced")
  t:expect(arm):equals({ { platform = "linux/arm64", arch = "arm64", runner = "ubuntu-24.04-arm" } })
  local bad, none = resolve("linux/s390x", "unknown")
  t:expect(bad.code, "an unknown platform fails the job"):never():equals(0)
  t:expect(bad.stdout, "and says why"):contains("::error::P6M_IMAGE_PLATFORMS")
  t:expect(none, "no matrix is written"):is_nil()

  for _, s in ipairs(steps(t:use(rendered).path)) do
    t:expect(s.uses, s.file .. " " .. s.job .. " sets up no QEMU"):never():contains("qemu")
  end
end)

-- `docker` stubbed to record its calls; `imagetools inspect --raw` prints a manifest.
local STUB_DOCKER = [[#!/bin/sh
echo "$*" >> "$CALLS"
[ "$3" = inspect ] && echo '{}'
exit 0
]]

local function manifest_step(t, digests, label)
  local publish = workflow(t, BUILD).jobs.publish
  local script = script_of(t, publish, "manifest", "x")
  local dir = t:tempdir(label .. "-env")
  local temp, bin = dir .. "/runner", dir .. "/bin"
  fs.mkdir(temp .. "/digests")
  fs.mkdir(bin)
  fs.write(bin .. "/docker", STUB_DOCKER)
  shell.run({ "chmod", "+x", bin .. "/docker" }, { check = true })
  for i, d in ipairs(digests) do fs.write(temp .. "/digests/digest-" .. i .. ".txt", d .. "\n") end
  fs.write(dir .. "/calls", "")
  local r = run_script(t, label, script, {
    PATH = bin .. ":" .. os.getenv("PATH"), RUNNER_TEMP = temp, CALLS = dir .. "/calls",
  })
  return r, fs.read(dir .. "/calls")
end

prova.test("the manifest takes every platform digest, and fails without them", {
  covers = { D .. "manifest-needs-every-digest" },
}, function(t)
  local ok, calls = manifest_step(t, { "sha256:aaa", "sha256:bbb" }, "two")
  t:expect(ok.code, ok.stdout .. ok.stderr):equals(0)
  local repo = "x/x-docker-local/applications/x"
  t:expect(calls):contains("imagetools create -t " .. repo .. ":x " .. repo .. "@sha256:aaa " .. repo .. "@sha256:bbb\n")

  local missing, none = manifest_step(t, {}, "none")
  t:expect(missing.code, "no digest files fails the step"):never():equals(0)
  t:expect(none, "no manifest is created"):never():contains("imagetools create")
end)

prova.test("the release carries the digest, and promotion targets what the build published", {
  covers = { D .. "release-wiring" },
}, function(t)
  local build, promote = workflow(t, BUILD), workflow(t, PROMOTE)
  t:expect(build.env):equals({ IMAGE_NAME = "example-service", APPLICATION_NAME = "example-service" })
  t:expect(promote.env, "promote names what build published"):equals(build.env)

  local push = step_using(t, build.jobs.image, "docker/build-push-action@v7")
  t:expect(push.with.file):equals(".platform/docker/prd/Dockerfile")

  local publish = build.jobs.publish
  t:expect(step_named(t, publish, "Make Artifacts").run):contains("${{ steps.manifest.outputs.digest }}' | tee digest.txt")
  t:expect(step_using(t, publish, "ncipollo/release-action@v1").with):matches({
    name = "Version ${{ needs.build.outputs.version }}",
    tag = "${{ needs.build.outputs.tag }}",
    artifacts = "digest.txt",
  })
  t:expect(build.jobs.build.outputs):equals({
    version = "${{ steps.cut-patch.outputs.version }}", tag = "${{ steps.cut-patch.outputs.tag }}",
  })
  t:expect(step_using(t, publish, "p6m-actions/platform-application-manifest-dispatch@v1").with):matches({
    environment = "dev",
    digest = "${{ steps.manifest.outputs.digest }}",
    ["image-name"] = "${{ env.IMAGE_NAME }}",
    ["directory-name"] = "${{ env.APPLICATION_NAME }}",
  })
  t:expect(step_using(t, promote.jobs.promote, "p6m-actions/release-promote-to-environment@v1").with):matches({
    tag = "${{ inputs.tag }}",
    environment = "${{ inputs.environment }}",
    ["image-name"] = "${{ env.IMAGE_NAME }}",
    ["directory-name"] = "${{ env.APPLICATION_NAME }}",
  })
end)
