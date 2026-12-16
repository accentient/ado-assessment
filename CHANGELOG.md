# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Read-only assessment of an Azure DevOps Services organization: projects, teams, security groups,
  people, work items, repositories, pipelines, feeds, wikis, test plans, service connections, and
  agent pools.
- Assess every project, named projects, or the projects listed in a CSV file.
- Markdown report and JSON output written to `reports/`.
- PAT stored in Windows Credential Manager, with `Save-AdoPat`, `Remove-AdoPat`, and
  `Test-AdoConnection` helpers.
- Hermetic Pester test suite, including an end-to-end run against a fake organization. It runs in
  GitHub Actions on PowerShell 7 and Windows PowerShell 5.1.
- Client files: copy `src/ClientTemplate.ps1` to `clients/<client>/<client>.ps1` to keep each
  client's organization, PAT, and scope (every project, or a list) in one file. Reports from a
  client file go to `clients/<client>/reports/`. The `clients/` folder is gitignored.
- `src/AssessADO.ps1` accepts parameters (`-Organization`, `-Pat`, `-CredentialName`, `-All`,
  `-Projects`, `-CsvPath`, `-ReportFolder`, `-TestConnection`). Run with none, it still uses `Main`.
- The organization can be given as a bare name as well as a URL.
- A printable Word report (`.docx`) next to the Markdown and JSON, built by Word from the Markdown
  report: landscape, cover page, table of contents, a confidential header, and page X of Y. Needs
  Word installed; skipped with a note otherwise.

### Changed

- Renamed `src/AssessProjects.ps1` to `src/AssessADO.ps1`.
- Folded `CODE_OF_CONDUCT.md`, `CONTRIBUTING.md`, and `SECURITY.md` into the README.
- Relicensed from MIT to the Unlicense, and marked the code as AI-generated with no copyright
  claimed.

[Unreleased]: https://github.com/accentient/ado-assessment/commits/main
