# conda-hello-world

A simple Flask application packaged with Conda, designed to demonstrate JFrog Artifactory and Xray integration. Dependencies are **intentionally pinned to older versions** with known CVEs and mixed open-source licenses.

> **Do NOT use these dependency versions in production.**

## Dependencies & Licenses

| Package        | Version  | License                        | Known CVEs? |
|---------------|----------|--------------------------------|-------------|
| Flask          | 2.2.5    | BSD-3-Clause                   | Yes         |
| Jinja2         | 3.1.2    | BSD-3-Clause                   | Yes         |
| Werkzeug       | 2.2.3    | BSD-3-Clause                   | Yes         |
| requests       | 2.28.2   | Apache-2.0                     | Yes         |
| urllib3        | 1.26.15  | MIT                            | Yes         |
| cryptography   | 41.0.3   | Apache-2.0 / BSD-3-Clause     | Yes         |
| Pillow         | 10.0.0   | HPND                           | Yes         |
| PyYAML         | 6.0.1    | MIT                            | Yes         |
| numpy          | 1.24.3   | BSD-3-Clause                   | Yes         |
| MarkupSafe     | 2.1.3    | BSD-3-Clause                   | Yes         |

## Quick Start

```bash
# Create the environment
conda env create -f environment.yml

# Activate
conda activate conda-hello-world

# Run the app
python -m app.main
```

The app starts on `http://localhost:5000`. Available endpoints:

| Endpoint          | Description                              |
|-------------------|------------------------------------------|
| `GET /`           | App info                                 |
| `GET /health`     | Health check                             |
| `GET /packages`   | List installed packages with licenses    |
| `GET /demo/numpy` | Eigenvalue decomposition demo            |
| `GET /demo/crypto`| Fernet encryption round-trip demo        |
| `GET /demo/pillow`| PNG image generation demo                |
| `GET /demo/requests`| External HTTP request demo             |

## Building with Conda

```bash
conda install conda-build
conda build recipe/ --output-folder dist/ --no-anaconda-upload
```

## Building with JFrog CLI

The build script reads from your existing JFrog CLI configuration. Configure it once, then run:

```bash
# One-time: configure JFrog CLI (already done if you use `jf` day-to-day)
jf config add my-server --url="https://your-instance.jfrog.io" --access-token="<token>" --interactive=false

# Run the build
export CONDA_VIRTUAL_REPO="cg-lab-conda-virtual"
export JF_PROJECT="my-project-key"    # optional
./scripts/build.sh
```

Environment variables:

| Variable | Default | Description |
|---|---|---|
| `CONDA_VIRTUAL_REPO` | *(required)* | Virtual Conda repo (aggregates local + remote) for resolution |
| `CONDA_LOCAL_REPO` | `CONDA_VIRTUAL_REPO` | Local Conda repo for uploads (set if virtual has no default deploy target) |
| `JF_PROJECT` | *(empty)* | JFrog Project key — passed to `upload`, `audit`, `scan`, `bp` |
| `BUILD_NAME` | `cg-conda-hello-world` | Build name in Artifactory |
| `BUILD_NUMBER` | `<BUILD_NAME>-<timestamp>` | Build number (e.g. `cg-conda-hello-world-1744148811`) |
| `SKIP_AUDIT` | `false` | Set `true` to skip curation/Xray audit |

All temporary files (`.netrc`, `.condarc`) are created in a system temp directory outside the repo tree and cleaned up on exit — nothing on your system is modified.

The script will:
1. Validate the existing JFrog CLI config and extract the server URL
2. Create isolated `.condarc` / `.netrc` in a temp directory
3. Configure Conda channels to resolve from the Conda virtual repo
4. Configure JFrog CLI pip resolver for curation/audit
5. Run curation audit and Xray/JAS audit
6. Build the Conda package
7. Scan artifacts with Xray
8. Upload the package to Artifactory (via `CONDA_LOCAL_REPO`)
9. Collect and publish build-info (env + VCS)

## CI/CD

Three GitHub Actions workflows are provided:

| Workflow | Trigger | Description |
|---|---|---|
| `build.yml` | Push / PR to `main` | Basic build & test (multi-OS matrix) |
| `jf-cli.yml` | Push to `main` / manual | Full JFrog pipeline (OIDC, audit, build-info, Xray) |
| `frogbot-scan-pr.yml` | PR to `main` | Frogbot security scan on pull requests |

Configure these GitHub repository **variables** and **secrets**:

| Name | Type | Description |
|---|---|---|
| `JF_NAME` | Variable | JFrog instance name (e.g. `myco` for `myco.jfrog.io`) |
| `JF_OIDC_PROVIDER_NAME` | Variable | OIDC provider name configured in JFrog |
| `JF_PROJECT_KEY` | Variable | JFrog Project key (passed to upload, audit, scan, bp) |
| `JF_URL` | Variable | Full JFrog platform URL (for Frogbot) |
| `JF_LOG_LEVEL` | Variable | CLI log level for Frogbot (e.g. `DEBUG`) |
| `JF_GITHUB_TOKEN` | Secret | GitHub token for Frogbot git operations |

## Known Issues

1. **`jf pipc` required for curation/audit** — `jf ca` and `jf audit --pip` require a pip resolver config even in Conda projects, because JFrog CLI audits Python projects via pip under the hood. The build script runs `jf pipc --global --repo-resolve` to satisfy this, using the Conda virtual repo (which also proxies PyPI when configured).

2. **All build-info enrichment commands require `--project` when a project key is used** — JFrog CLI stores local build-info partials in a directory hashed from `buildName + buildNumber + projectKey`. If `jf rt upload` and `jf rt bp` use `--project` but `jf rt bce`, `jf rt bag`, and `jf rt bad` do not, their partials are written to a different directory and are silently ignored at publish time — resulting in build-info with artifacts but no environment, VCS, or dependencies. The fix is to pass `--project` consistently to every build-info command (`upload`, `bce`, `bag`, `bad`, `bp`).
