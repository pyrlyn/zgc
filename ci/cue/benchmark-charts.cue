package ci

import (
	shared "github.com/pyrlyn/ci/steps"
)

workflows: "benchmark-charts": {
	name: "Benchmark charts"

	// Regenerates the benchmark SVG charts with pyrlyn-charts (https://github.com/pyrlyn/benchcharts) from
	// the committed data and fails if they differ from the committed SVGs. PNGs are not compared: their
	// pixels depend on the renderer and the installed fonts.
	on: {
		push: {
			branches: ["main"]
			paths: [
				"docs/benchmarks/**",
				"bench/workloads/report.py",
				".github/workflows/benchmark-charts.yml",
			]
		}
		// Called by ci.yml on pull requests that change the same paths, and on manual runs.
		workflow_call:     null
		workflow_dispatch: null
	}
	permissions: contents: "read"
	concurrency: {
		group:                "benchmark-charts-${{ github.event_name }}-${{ github.ref }}"
		"cancel-in-progress": true
	}
	jobs: charts: {
		name:              "charts (regenerate and compare)"
		"runs-on":         "ubuntu-26.04"
		"timeout-minutes": 10
		steps: [{
			uses: shared.#Actions.checkout.ref
			with: "persist-credentials": false
		}, {
			name: "Install pyrlyn-charts"
			run: """
				python3 -m venv "$RUNNER_TEMP/charts-venv"
				"$RUNNER_TEMP/charts-venv/bin/pip" install -r docs/benchmarks/charts/requirements.txt

				"""
		}, {
			name: "Regenerate the SVG charts"
			run: """
				"$RUNNER_TEMP/charts-venv/bin/python" docs/benchmarks/charts/zgc_charts.py --no-png

				"""
		}, {
			name: "Committed SVGs are up to date"
			run: """
				git status --short
				git diff --exit-code --stat -- '*.svg'

				"""
		}]
	}
}
