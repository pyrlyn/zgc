package ci

import (
	"github.com/pyrlyn/ci/pipeline"
	shared "github.com/pyrlyn/ci/steps"
)

// Order: the chart check when the charts changed, then the Linux tests, then macOS; a failed job
// stops the rest. The repository has no linter.
// A pull request starts CI once, when it is opened or marked ready for review; drafts and later
// pushes start nothing. Comment `/ci` or `run ci` on the pull request to run it for the last commit
// (ci-command.yml). `manual-result` copies the result of such a run to the commit.
// release.yml looks for the jobs `test (ubuntu-latest)` and `test (macos-latest)` by name.
workflows: ci: {
	name: "CI"
	on: {
		push: branches:      ["main"]
		pull_request: types: pipeline.#PullRequestTypes
		workflow_dispatch: null
	}

	// A pull request and the manual runs on its branch share a group, so a new run replaces the old one.
	concurrency: pipeline.#Concurrency & {#push: "ref"}
	permissions: contents: "read"
	jobs: {
		workflows: pipeline.#Generated
		// Pushes to main start benchmark-charts.yml themselves, with a path filter.
		changes: {
			name:              "changed files"
			if:                "github.event_name == 'pull_request' && !github.event.pull_request.draft"
			"runs-on":         "ubuntu-latest"
			"timeout-minutes": 5
			permissions: "pull-requests": "read"
			outputs: charts:              "${{ steps.files.outputs.charts }}"
			steps: [{
				id:    "files"
				shell: "bash"
				env: {
					GH_TOKEN: "${{ github.token }}"
					PR:       "${{ github.event.pull_request.number }}"
				}
				run: """
					files=$(gh api --paginate "repos/$GITHUB_REPOSITORY/pulls/$PR/files" --jq '.[] | .filename, (.previous_filename // empty)')
					charts=false
					if grep -qE '^(docs/benchmarks/|bench/workloads/report\\.py$|\\.github/workflows/benchmark-charts\\.yml$)' <<<"$files"; then
					  charts=true
					fi
					echo "charts=$charts" >> "$GITHUB_OUTPUT"

					"""
			}]
		}
		charts: {
			needs: ["workflows", "changes"]
			if:    "${{ !failure() && !cancelled() && (github.event_name == 'workflow_dispatch' || needs.changes.outputs.charts == 'true') }}"
			permissions: contents: "read"
			uses: "./.github/workflows/benchmark-charts.yml"
		}
		"test-linux": {
			name:              "test (ubuntu-latest)"
			needs:             ["changes", "charts"]
			if:                "${{ !failure() && !cancelled() && (github.event_name != 'pull_request' || !github.event.pull_request.draft) }}"
			"runs-on":         "ubuntu-latest"
			"timeout-minutes": 45
			steps: [{
				uses: shared.#Actions.checkout.ref
			}, {
				uses: shared.#Actions.mise.ref
				with: version: "2026.12.15"
			}, {
				run: "python3 scripts/test_release_version.py"
			}, {
				run: "zig version"
			}, {
				run: "zig build test --summary all"
			}, {
				run: "zig build test -Dleakcheck --summary all"
			}, {
				run: "zig build test -Dpool --summary all"
			}, {
				run: "zig build test -Dplain-malloc --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false -Dleakcheck --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false -Dpool --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false -Dplain-malloc --summary all"
			}]
		}
		"test-macos": {
			name:              "test (macos-latest)"
			needs:             "test-linux"
			if:                "${{ !failure() && !cancelled() && needs.test-linux.result == 'success' }}"
			"runs-on":         "macos-latest"
			"timeout-minutes": 45
			steps: [{
				uses: shared.#Actions.checkout.ref
			}, {
				uses: shared.#Actions.mise.ref
				with: version: "2026.12.15"
			}, {
				run: "python3 scripts/test_release_version.py"
			}, {
				run: "zig version"
			}, {
				run: "zig build test --summary all"
			}, {
				run: "zig build test -Dleakcheck --summary all"
			}, {
				run: "zig build test -Dpool --summary all"
			}, {
				run: "zig build test -Dplain-malloc --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false -Dleakcheck --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false -Dpool --summary all"
			}, {
				run: "zig build test -Dgc=perceus -Dperceus-generations=false -Dplain-malloc --summary all"
			}]
		}
		"manual-result": pipeline.#ManualResult & {needs: ["workflows", "changes", "charts", "test-linux", "test-macos"]}
	}
}
