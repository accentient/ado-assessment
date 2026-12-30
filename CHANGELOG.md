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
- Client name (`$ClientName`) on the report's cover and in every Word page header.
- A *Last activity* table per project: last Git push, TFVC check-in, work item change, pipeline
  run, release deployment, test run, and package published.
- Summaries instead of long lists: people by kind, role, and access level; build pipelines by kind,
  status, and how recently run; release pipelines with their last release and deployment. Client
  file switches `$ShowMembers`, `$ShowPeople`, `$ShowPipelines`, and `$ShowReleasePipelines` list
  them in full.
- Test plans section (plans, suites, test cases, runs) and Artifacts section (last package
  published, upstream sources, retention).
- TFVC appears in the Repositories section next to Git, with its latest check-in.
- In the Word report, each section starts on a new page and is listed in the table of contents.
- *How the teams work* after At a glance: backlog levels, parent links, bugs, tasks, board columns,
  sprint length and cadence, planning increments, and shared or unowned area paths.
- Area paths and Iterations sections (iterations summarized unless `$ShowIterations` is on); per-team settings and an area ownership matrix under Teams;
  a description of each work item type; work items by team and type at the end of the report.
- Organization-scoped feeds in Artifacts, with a Scope column.
- Security groups someone added to the project are marked with an asterisk.
- A printable Word report (`.docx`), built by Word: portrait pages, turned
  landscape for a section with a wide table, a cover page, table of contents, a confidential
  header, and page X of Y. Needs Word installed; without it the report is written as Markdown
  (`.md`) instead. The `.md` is also kept when `-OutputPath` names one.
- *How each team works*, in both reports: per team, the items finished in the last 90 days, how many
  were in a sprint, closed by its end, broken into tasks, and estimated, the median cycle time,
  sprint length, capacity, and WIP limits. The anonymized report asks the AI to judge each team.
- Sprint goals: whether the Sprint Goal extension is installed, and how many of each team's sprints
  have a goal saved in it. Needs two more PAT scopes: Extensions (Read) and Extension Data (Read).
- Anonymized report (`-AnonymizedReport`, or `$AnonymizedReport` in a client file): a Markdown copy
  of the report with names replaced by aliases, and instructions for an AI to give its opinion of how
  the teams work. Off by default.

### Changed

- The Teams table shows team admins instead of the number of Project Administrators in each team.
- The summary table shows the total number of repositories; the Git and TFVC split is in the
  project's section. The repository table's "Last push" column is followed by the latest push.

- Security groups leave out the internal groups of each service connection, which repeated the
  same names once per connection, and the team groups, which are listed under Teams.

- Renamed `src/AssessProjects.ps1` to `src/AssessADO.ps1`.
- Folded `CODE_OF_CONDUCT.md`, `CONTRIBUTING.md`, and `SECURITY.md` into the README.
- Relicensed from MIT to the Unlicense, and marked the code as AI-generated with no copyright
  claimed.

[Unreleased]: https://github.com/accentient/ado-assessment/commits/main
