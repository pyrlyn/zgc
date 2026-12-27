package ci

import (
	shared "github.com/pyrlyn/ci/steps"
)

workflows: release: {
	name: "Release"
	on: workflow_dispatch: inputs: {
		operation: {
			description: "Prepare a version PR, or publish an already merged version PR"
			type:        "choice"
			options:     ["prepare", "publish"]
			required:    true
		}
		bump: {
			description: "Version bump (prepare only)"
			type:        "choice"
			options:     ["initial", "major", "minor", "patch"]
			default:     "patch"
		}
		pull_request: {
			description: "Merged version PR number (publish only)"
			type:        "string"
			default:     ""
		}
	}
	concurrency: {
		group:                "release-main"
		"cancel-in-progress": false
	}
	permissions: contents: "read"
	jobs: {
		prepare: {
			if:        "inputs.operation == 'prepare' && github.ref == 'refs/heads/main'"
			"runs-on": "ubuntu-latest"
			permissions: {
				contents:        "write"
				"pull-requests": "write"
				actions:         "write"
			}
			steps: [{
				uses: shared.#Actions.checkout.ref
				with: {
					ref:           "main"
					"fetch-depth": 0
				}
			}, {
				name: "Prepare version PR"
				env: {
					GH_TOKEN: "${{ github.token }}"
					BUMP:     "${{ inputs.bump }}"
				}
				shell: "bash"
				run: """
					set -euo pipefail
					latest_tag=$(git tag --list | grep -E '^v(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$' | sort -V | tail -1 || true)
					if [[ -n "$latest_tag" ]]; then
					  gh release view "$latest_tag" --json isDraft --jq '.isDraft' | grep -Fx false
					fi
					version=$(python3 scripts/release_version.py prepare --kind "$BUMP" --latest "${latest_tag#v}")
					branch="release/v$version"
					if git ls-remote --exit-code --heads origin "$branch" >/dev/null; then
					  echo "::error::Release branch already exists: $branch"
					  exit 1
					fi
					if git rev-parse --verify "refs/tags/v$version" >/dev/null 2>&1; then
					  echo "::error::Release tag already exists: v$version"
					  exit 1
					fi
					git config user.name 'github-actions[bot]'
					git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
					git switch -c "$branch"
					git add build.zig.zon RELEASE_VERSION
					git commit -m "chore(release): v$version"
					git push origin "$branch"
					gh pr create --base main --head "$branch" --title "Release v$version" --body "Version-only release PR. Merge after all required checks pass; then dispatch the publish operation with this PR number."
					# GITHUB_TOKEN-created PRs do not automatically trigger normal PR workflows.
					# CI supports workflow_dispatch; run it against this exact release branch.
					gh workflow run ci.yml --ref "$branch"

					"""
			}]
		}
		publish: {
			if:        "inputs.operation == 'publish' && github.ref == 'refs/heads/main'"
			"runs-on": "ubuntu-latest"
			permissions: {
				contents:        "write"
				"pull-requests": "read"
				actions:         "read"
			}
			steps: [{
				uses: shared.#Actions.checkout.ref
				with: {
					ref:           "main"
					"fetch-depth": 0
				}
			}, {
				name: "Verify merged version PR and exact CI"
				env: {
					GH_TOKEN:   "${{ github.token }}"
					RELEASE_PR: "${{ inputs.pull_request }}"
				}
				shell: "bash"
				run: """
					set -euo pipefail
					[[ "$RELEASE_PR" =~ ^[1-9][0-9]*$ ]]
					pr=$(gh pr view "$RELEASE_PR" --json state,baseRefName,headRefName,mergeCommit,files)
					jq -e '.state == "MERGED" and .baseRefName == "main" and .mergeCommit.oid != null and (.files | map(.path) | index("RELEASE_VERSION") != null) and (.files | all(.path == "RELEASE_VERSION" or .path == "build.zig.zon"))' <<<"$pr" >/dev/null
					marker_sha=$(jq -r .mergeCommit.oid <<<"$pr")
					target_sha=$(git rev-parse HEAD)
					# Fail if main moved between dispatch and checkout; the user must
					# dispatch again for the newly reviewed and validated main.
					[[ "$target_sha" == "$GITHUB_SHA" && "$target_sha" == "$(git rev-parse origin/main)" ]]
					git merge-base --is-ancestor "$marker_sha" "$target_sha"
					current=$(python3 scripts/release_version.py verify)
					git checkout --detach "$marker_sha"
					version=$(python3 scripts/release_version.py verify)
					[[ "$current" == "$version" ]]
					[[ "$(jq -r .headRefName <<<"$pr")" == "release/v$version" ]]
					git checkout --detach "$target_sha"
					[[ "$(python3 scripts/release_version.py verify)" == "$version" ]]
					# The marker PR is an ancestor and the version is unchanged, but the
					# release must contain and test every subsequent main change.
					run=$(gh run list --workflow ci.yml --branch main --commit "$target_sha" --event push --limit 50 --json databaseId,headSha,status,conclusion --jq '[.[] | select(.headSha == "'"$target_sha"'" and .status == "completed" and .conclusion == "success")] | first | .databaseId // empty')
					[[ -n "$run" ]] || { echo "::error::Exact release target has no successful main push CI run"; exit 1; }
					gh run view "$run" --json jobs --jq '.jobs' | jq -e '([.[] | select(.name == "test (ubuntu-latest)" and .conclusion == "success")] | length == 1) and ([.[] | select(.name == "test (macos-latest)" and .conclusion == "success")] | length == 1)' >/dev/null
					tag="v$version"
					if git rev-parse --verify "refs/tags/$tag" >/dev/null 2>&1 || gh release view "$tag" >/dev/null 2>&1; then
					  echo "::error::Tag or release already exists: $tag"
					  exit 1
					fi
					# Also fail closed if main changed while its exact checks were examined.
					[[ "$(git ls-remote origin refs/heads/main | cut -f1)" == "$target_sha" ]]
					gh release create "$tag" --target "$target_sha" --title "$tag" --generate-notes

					"""
			}]
		}
	}
}
