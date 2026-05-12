# Sync Azure Private Marketplace Action

GitHub Action to synchronize Azure Private Marketplace offers from repository-managed JSON files.

This action is designed for GitHub Marketplace publishing and reuse in other workflows.

## What It Does

- Reads one JSON file per offer from a root folder (default: `offers`).
- Creates or updates each offer in your Azure Private Marketplace.
- Optionally applies overrides from a file or inline JSON.
- Handles offers present in Azure but missing from the repository:
	- If `remove-missing: true`, removes them.
	- Otherwise, emits warnings (supports fail-on-warning).

## Prerequisites

- A workflow step that authenticates to Azure before this action (for example `azure/login`).
- Permission to manage private store offers.
- PowerShell access to `Az.Accounts` and `Az.Marketplace` modules (the action auto-installs when needed).

## Offer File Structure

Place one JSON file per offer in the configured folder.

Minimal example (`offers/contoso.vm.json`):

```json
{
	"offerId": "contoso.virtual-machine",
	"specificPlanIdsLimitation": ["small", "medium", "large"]
}
```

Supported fields:

- `offerId` (optional if file name should be used as fallback)
- `specificPlanIdsLimitation` or `planIds` or `plans` (array of strings)

If `offerId` is omitted, the file name without `.json` is used.

## Inputs

- `offers-root`: folder with offer JSON files. Default: `offers`
- `private-store-id`: target private store id. Optional auto-detection when exactly one store exists.
- `remove-missing`: remove Azure offers not present in repository. Default: `false`
- `overrides-file`: optional path to overrides JSON (object keyed by offerId)
- `overrides-json`: optional inline JSON overrides (object keyed by offerId)
- `fail-on-warning`: fail workflow if warnings exist. Default: `false`
- `dry-run`: print planned changes only. Default: `false`

## Outputs

- `synced-count`
- `removed-count`
- `warning-count`

## Overrides Format

Overrides are keyed by `offerId`.

Example (`examples/overrides.json`):

```json
{
	"contoso.virtual-machine": {
		"specificPlanIdsLimitation": ["small", "medium"]
	}
}
```

Precedence:

1. Base offer files
2. `overrides-file`
3. `overrides-json`

## Usage Example

```yaml
name: Sync private marketplace

on:
	workflow_dispatch:
	push:
		branches: [main]
		paths:
			- 'offers/**'
			- '.github/workflows/sync-private-marketplace.yml'

permissions:
	id-token: write
	contents: read

jobs:
	sync:
		runs-on: ubuntu-latest
		steps:
			- name: Checkout
				uses: actions/checkout@v4

			- name: Azure login
				uses: azure/login@v2
				with:
					client-id: ${{ secrets.AZURE_CLIENT_ID }}
					tenant-id: ${{ secrets.AZURE_TENANT_ID }}
					subscription-id: ${{ secrets.AZURE_SUBSCRIPTION_ID }}

			- name: Sync private marketplace offers
				uses: nikomix/sync-az-private-marketplace@v1
				with:
					offers-root: offers
					private-store-id: ${{ secrets.AZURE_PRIVATE_STORE_ID }}
					remove-missing: false
					fail-on-warning: false
```

## Publishing Best Practices

- Keep immutable release tags (for example `v1`, `v1.0.3`).
- Use semantic versioning and move major tag (`v1`) to latest compatible release.
- Keep `action.yml` at repository root.
- Provide a clear README and stable inputs/outputs.
- Validate script quality in CI before tagging releases.

## Release Workflow

This repository includes `.github/workflows/release.yml` to automate version tags and releases.

How it works:

- Trigger with `workflow_dispatch`.
- If `version_override` is provided, that exact version is used.
- If `version_override` is empty, the workflow auto-increments from the latest `vX.Y.Z` tag using `bump` (`patch`, `minor`, `major`).
- Creates a new immutable tag (for example `v1.2.4`).
- Force-updates the major tag (for example `v1`) to point to the new release.
- Creates a GitHub Release with generated notes.

Examples:

- Automatic patch bump from latest tag:
	- `version_override`: empty
	- `bump`: `patch`
- Manual override:
	- `version_override`: `2.0.0`
	- `bump`: ignored

Use `dry_run: true` to preview the computed version without creating tags or a release.

## Security Notes

- Prefer OIDC with `azure/login` over long-lived credentials.
- Use least privilege for the Azure principal used in workflows.

## Local Dry Run

The script supports dry-run mode in CI:

```powershell
./scripts/sync-private-marketplace.ps1 -OffersRoot offers -DryRun true
```

## License

MIT