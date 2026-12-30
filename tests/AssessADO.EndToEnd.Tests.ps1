##################################################################################################
# End-to-end tests for AssessADO.ps1.
#
# A full assessment runs against "contoso", the fake organization in tests/FakeAdo.ps1, with only
# Invoke-WebRequest and Get-AdoPat mocked. Everything between them is the real script: paging,
# group expansion, every collector, error handling, and both report writers. The fake has one
# healthy project and one the token can only partly read, so the report's n/a and Warnings paths
# are covered as well as the happy one.
#
# Every test is hermetic. Nothing here resolves a credential or reaches Azure DevOps, and reports
# are written to Pester's TestDrive.
##################################################################################################

BeforeAll {
  $script:scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'src/AssessADO.ps1'

  # Load the functions without running Main.
  $global:AssessAdoLoadFunctionsOnly = $true
  . $script:scriptPath
  . (Join-Path $PSScriptRoot 'FakeAdo.ps1')

  function Assert-Line($Lines, [string]$Pattern) {
    # At least one line of the report matches the pattern.
    @($Lines | Where-Object { $_ -match $Pattern }) | Should -Not -BeNullOrEmpty -Because "a line should match $Pattern"
  }

  function Use-FakeOrganization {
    # Call from a BeforeAll: mocks live in the block that defines them.
    $script:AdoOrgUrl = 'https://dev.azure.com/contoso/'
    $script:AdoCredentialName = 'contoso-assessment-PAT'
    Reset-FakeAdo
    Mock Get-AdoPat { 'fake-pat' }
    Mock Invoke-WebRequest { Invoke-FakeAdo -Uri $Uri -Headers $Headers -Method $Method }
    Mock Write-Host { }
    # Word is driven for real only in AssessADO.Word.Tests.ps1.
    Mock Export-WordReport { $Path }
  }
}

AfterAll {
  # Leave the session as we found it, or the next F5 on the script would skip Main.
  Remove-Variable -Name AssessAdoLoadFunctionsOnly -Scope Global -ErrorAction SilentlyContinue
}

Describe 'A full assessment of a fake organization' {

  BeforeAll {
    Use-FakeOrganization
    $script:reportPath = Join-Path $TestDrive 'ADO-Assessment-test.md'
    # Every list switched on here; 'Summarizing by default' covers the defaults.
    $script:results = AssessProjects -All -OutputPath $script:reportPath -ClientName 'Contoso Ltd' `
      -ShowMembers -ShowPeople -ShowPipelines -ShowReleasePipelines -ShowIterations -SaveJson
    # The report is UTF-8 without a byte order mark; Windows PowerShell would read it as ANSI.
    $script:report = Get-Content -Path $script:reportPath -Raw -Encoding UTF8
    $script:lines = @(Get-Content -Path $script:reportPath -Encoding UTF8)
    $script:portfolio = $script:results | Where-Object Name -eq 'Portfolio'
    $script:legacy = $script:results | Where-Object Name -eq 'Legacy'

    function Get-Section([string]$Heading) {
      # The report lines from a project's "## Heading" up to the next "## ".
      $start = [array]::IndexOf($script:lines, "## $Heading")
      $end = $start + 1
      while ($end -lt $script:lines.Count -and $script:lines[$end] -notlike '## *') { $end++ }
      return $script:lines[$start..($end - 1)]
    }
  }

  Context 'the Word report' {

    It 'is built from the same Markdown as the .md report, next to it' {
      $expected = [IO.Path]::ChangeExtension($script:reportPath, '.docx')
      Should -Invoke Export-WordReport -Times 1 -Exactly -Scope Describe -ParameterFilter {
        $Path -eq $expected -and $Markdown -eq $script:report -and $Organization -eq 'contoso'
      }
    }
  }

  Context 'staying read-only and hermetic' {

    It 'sent every request as a GET' {
      $script:FakeRequests.Count | Should -BeGreaterThan 50
      @($script:FakeRequests | Where-Object Method -ne 'Get') | Should -BeNullOrEmpty
    }

    It 'authenticated every request with the fake token, never a stored one' {
      # The real Get-AdoPat is replaced by a guard that throws, so this header can only come from
      # the mock.
      $expected = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':fake-pat'))
      @($script:FakeRequests | Where-Object Authorization -ne $expected) | Should -BeNullOrEmpty
    }

    It 'only called endpoints the fake organization knows' {
      @($script:FakeUnrouted) | Should -BeNullOrEmpty
    }
  }

  Context 'output files' {

    It 'writes the Markdown report and, with -SaveJson, the JSON next to it' {
      $script:reportPath | Should -Exist
      [IO.Path]::ChangeExtension($script:reportPath, '.json') | Should -Exist
    }

    It 'returns one result per project, sorted by name' {
      @($script:results.Name) -join ',' | Should -Be 'Legacy,Portfolio'
    }

    It 'puts everything behind the report in the JSON' {
      $json = Get-Content -Path ([IO.Path]::ChangeExtension($script:reportPath, '.json')) -Raw | ConvertFrom-Json
      @($json).Count | Should -Be 2
      $p = @($json) | Where-Object Name -eq 'Portfolio'
      @($p.Security.People).Count | Should -Be 6
      ($p.Security.People | Where-Object DisplayName -eq 'Avery Park').Descriptor | Should -Be 'aad.avery'
      @(($json | Where-Object Name -eq 'Legacy').Errors).Count | Should -Be 2
    }
  }

  Context 'the organization summary' {

    It 'summarizes the healthy project' {
      $script:report | Should -Match '(?m)^\| Portfolio \| Contoso Scrum \(Scrum\) \| 1 \| 6 \| 1 \| 4 \| 2 \| 5 \| 552 \| 3 \| 2 \| 2 \| 2 \| 2026-09-15 \('
    }

    It 'shows n/a where the token could not read' {
      $script:report | Should -Match '(?m)^\| Legacy \| Agile \| 0 \| 0 \| 0 \| 0 \| 0 \| 2 \| n/a \| 1 \| 0 \| 0 \| 1 \|'
    }

    It 'names the client' {
      $script:lines | Should -Contain '**Client:** Contoso Ltd  '
    }
  }

  Context 'teams, groups, and people' {

    It 'shows the inherited process with its parent' {
      $script:portfolio.Core.Process | Should -Be 'Contoso Scrum'
      $script:portfolio.Core.ProcessParent | Should -Be 'Scrum'
      $script:lines | Should -Contain '| Process | Contoso Scrum (inherited from Scrum) |'
    }

    It 'counts a team by its people, expanding the Entra group inside it' {
      $team = $script:portfolio.Security.Teams[0]
      $team.People | Should -Be 3
      $team.Contributors | Should -Be 3
      $team.ProjectAdmins | Should -Be 1
      $team.IsDefault | Should -BeTrue
      $script:lines | Should -Contain '| Portfolio Team (default) | 3 | 3 | 0 | Avery Park | Avery Park, Blake Chen, Casey Diaz [via groups: Developers] |'
    }

    It 'lists a group it could not expand' {
      $script:lines | Should -Contain '| Release Approvers * | 1 | 1 | Offshore Contractors |'
    }

    It 'leaves out service connections'' internal groups, and lists teams only under Teams' {
      $script:portfolio.Security.OmittedServiceGroups | Should -Be 1
      $script:portfolio.Security.Groups.Name | Should -Not -Contain 'Endpoint Administrators'
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '### Security groups (5)'
      $section | Should -Not -Contain '| Portfolio Team | 3 | 1 |  |'
      $section | Should -Contain 'Groups marked * were added to the project; Azure DevOps does not create them. Team groups are listed under Teams. 1 internal groups that belong to service connections are not shown.'
    }

    It 'summarizes people by kind, role, and access level' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '| User | 5 |'
      $section | Should -Contain '| Service principal | 1 |'
      $section | Should -Contain '| Contributors | 4 |'
      $section | Should -Contain '| Project Valid Users | 6 |'
      $section | Should -Contain '| Basic | 1 |'
      $section | Should -Contain '| Stakeholder | 1 |'
      $section | Should -Contain '| (no license found) | 4 |'
    }

    It 'resolves roles, teams, other groups, and access level for each person' {
      $script:lines | Should -Contain '| Avery Park | avery@contoso.example | User | Project Admin, Contributor | Portfolio Team |  | Basic | 2026-09-01 |'
      $script:lines | Should -Contain '| Blake Chen | blake@contoso.example | User | Contributor | Portfolio Team | Release Approvers | Stakeholder | 2026-08-15 |'
      $script:lines | Should -Contain '| Dana Evans | dana@contoso.example | User | Reader |  |  |  |  |'
    }

    It 'tells service principals from users' {
      ($script:portfolio.Security.People | Where-Object DisplayName -eq 'Contoso Build').Kind | Should -Be 'Service principal'
    }

    It 'shows an identity Graph cannot resolve by its descriptor' {
      $script:portfolio.Security.People.DisplayName | Should -Contain '(unresolved aad.ghost)'
    }
  }

  Context 'work items' {

    It 'counts work items per type, including custom and empty types' {
      $script:portfolio.WorkItems.Total | Should -Be 552
      $script:lines | Should -Contain '| Risk | 2 | Contoso.Risk |'
      $script:lines | Should -Contain '| Epic | 0 | Microsoft.VSTS.WorkItemTypes.Epic |'
      $script:lines | Should -Contain '| Impediment (disabled) | 0 | Microsoft.VSTS.WorkItemTypes.Impediment |'
    }

    It 'counts area and iteration paths' {
      $script:lines | Should -Contain '| Work item types | 5 | 552 work items, last change 2026-09-10; 3 area paths, 4 iteration paths |'
    }

    It 'builds the cross-project matrix, with - for a missing type and n/a for an unreadable count' {
      $script:lines | Should -Contain '| Work item type | Legacy | Portfolio | Total |'
      $script:lines | Should -Contain '| Bug | n/a | 30 | 30 |'
      $script:lines | Should -Contain '| User Story | n/a | - | 0 |'
      $script:lines | Should -Contain '| **Total** | n/a | **552** | **552** |'
    }
  }

  Context 'how the teams work' {

    It 'describes the backlog, parent links, bugs, tasks, and the board' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '**How the teams work**'
      $section | Should -Contain '- **Backlog levels:** Epics (Epic), then Backlog items (Product Backlog Item), then Tasks (Task).'
      $section | Should -Contain '- **Parent links:** 60 of 120 Product Backlog Items (50%) have an Epic as parent, 20 of them in another project; all 400 Tasks have a Product Backlog Item as parent.'
      $section | Should -Contain '- **Bugs:** the team tracks bugs on the backlog with Backlog items.'
      $section | Should -Contain '- **Tasks:** every team has Tasks in its area paths.'
      $section | Should -Contain '- **Boards:** every team has added or renamed columns on the Backlog items board (Code Review).'
    }

    It 'describes sprints, cadence, planning increments, and areas' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '- **Sprints:** most are 2 weeks long (2 of the 2 iterations the teams use).'
      Assert-Line $section '^- \*\*Cadence:\*\* 1 team has a sprint in progress \(\d{4}-\d\d-\d\d to \d{4}-\d\d-\d\d\)\.$'
      $section | Should -Contain '- **Planning increments:** 1 iteration of about 10 weeks contains shorter ones, which suggests quarterly or PI planning.'
      $section | Should -Contain '- **Areas:** teams own 1 of 3 area paths, directly or through a parent that includes its sub-areas. No area path is shared by two teams. 2 area paths belong to no team, holding 32 work items.'
    }

    It 'says whether teams save sprint goals, without quoting one' {
      (Get-Section 'Portfolio') | Should -Contain '- **Sprint goals:** The Sprint Goal extension is installed. Teams that saved a goal in the last 180 days: 1 of the 1 with sprints; with a goal for the sprint in progress: 0 of 1.'
      $script:report | Should -Not -BeLike '*pay by phone*'
    }

    It 'shows how each team works, from what it finished lately' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '| Portfolio Team | sprints, with WIP limits | 2 weeks | 1 of 2, 1 marked achieved | 1 of 2 | 3 | 1 |'
      $section | Should -Contain '| Portfolio Team | 12 | 75% | 89% | 50% | 75% | 6 | 50% | 6.5 days | 1 |'
    }

    It 'lists area paths with their teams and work items' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '### Area paths (3)'
      $section | Should -Contain '| Portfolio\A | Portfolio Team | 520 |'
      $section | Should -Contain '| Portfolio\B |  | 32 |'
    }

    It 'lists iterations with their dates, length, and the teams using them' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '### Iterations (3)'
      $section | Should -Contain '| Iterations | 3 |'
      $section | Should -Contain '| In progress | 1 |'
      $section | Should -Contain '| Most common length | 2 weeks (2) |'
      $section | Should -Contain '| Selected by at least one team | 3 |'
      Assert-Line $section '^\| Portfolio\\R1 \| \d{4}-\d\d-\d\d \| \d{4}-\d\d-\d\d \| 10 weeks \| 2 \| 1 \|$'
      Assert-Line $section '^\| Portfolio\\R1\\S2 \| \d{4}-\d\d-\d\d \| \d{4}-\d\d-\d\d \| 2 weeks \|  \| 1 \|$'
    }

    It 'shows how each team is set up and which areas it owns' {
      $section = Get-Section 'Portfolio'
      Assert-Line $section '^\| Portfolio Team \| 1 \| with requirements \| 2 \| \d{4}-\d\d-\d\d to \d{4}-\d\d-\d\d \| custom: Code Review \|$'
      $section | Should -Contain '| Area path | Portfolio Team |'
      $section | Should -Contain "| Portfolio\A | $([char]0x2713)+ |"
    }

    It 'explains what each work item type is for' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '- **Product Backlog Item**: Tracks an item of work on the backlog.'
      $section | Should -Contain '- **Bug**: Describes a divergence between required and actual behavior.'
      $section | Should -Contain '- **Risk**: no description.'
    }

    It 'counts work items by team at the end' {
      $script:lines | Should -Contain '## Work items by team'
      $script:lines | Should -Contain '| Type | Portfolio Team | No team | Project |'
      $script:lines | Should -Contain '| Product Backlog Item | 100 | 20 | **120** |'
      $script:lines | Should -Contain '| **Total** | **520** | **32** | **552** |'
    }
  }

  Context 'code, pipelines, and packages' {

    It 'flags empty and disabled repositories and sums their size' {
      $r = $script:portfolio.Repos
      $r.Count | Should -Be 3
      $r.Empty | Should -Be 1
      $r.Disabled | Should -Be 1
      $r.TotalSizeMB | Should -Be 6
      ($r.Repos | Where-Object Name -eq 'web').Branches | Should -Be 2
      ($r.Repos | Where-Object Name -eq 'web').LastAuthor | Should -Be 'Blake Chen'
    }

    It 'separates YAML from classic pipelines and counts the disabled ones' {
      # Per pipeline, not just the totals: swapping the two kinds would leave the totals unchanged.
      ($script:portfolio.Pipelines.Pipelines | Where-Object Name -eq 'web-ci').Kind | Should -Be 'YAML'
      ($script:portfolio.Pipelines.Pipelines | Where-Object Name -eq 'old-build').Kind | Should -Be 'Classic'
      ($script:portfolio.Pipelines.Pipelines | Where-Object Name -eq 'web-ci').LastResult | Should -Be 'succeeded'
      $script:lines | Should -Contain '| Build pipelines | 2 | 1 YAML, 1 classic, 1 paused/disabled, last run 2026-09-14 |'
    }

    It 'reports only the feeds that belong to the project, with the latest package published' {
      $script:portfolio.Feeds.Count | Should -Be 2
      $script:portfolio.Feeds.ProjectFeeds | Should -Be 1
      $script:portfolio.Feeds.Packages | Should -Be 4
      $script:legacy.Feeds.Count | Should -Be 1
      Assert-Line ($script:lines) '^\| contoso-packages \| Project \| 3 \| npm, NuGet \| 2026-09-11 \(.*\), Contoso\.Core 2\.1\.0 \| npmjs \| 20 versions \|$'
      Assert-Line (Get-Section 'Legacy') '^\| org-feed \| Organization \| 1 \| Maven \| 2026-03-01 \(.*\), shared-lib 4\.0\.0 \| off \|  \|$'
      # The organization's feed is read once, not once per project.
      @($script:FakeRequests | Where-Object { $_.Uri -like '*/_apis/packaging/feeds/f0/packages*' }).Count | Should -Be 1
    }

    It 'lists Git and TFVC repositories together, with the last push or check-in' {
      $script:portfolio.Repos.LastPushRepo | Should -Be 'web'
      Assert-Line ($script:lines) '^\| web \| Git \| main \| 2 \| 5 \| 2026-09-13 \(.*\) \| Blake Chen \|  \|$'
      $script:legacy.Repos.TfvcCount | Should -Be 1
      Assert-Line (Get-Section 'Legacy') '^\| \$/Legacy \| TFVC \|  \|  \|  \| 2026-08-01 \(.*\) \| Dana Evans \| changeset 42 \|$'
      Assert-Line ($script:lines) '^Last push: web, 2026-09-13 \(.*\), by Blake Chen\.$'
      Assert-Line (Get-Section 'Legacy') '^Last check-in: \$/Legacy, 2026-08-01 \(.*\), by Dana Evans\.$'
      $script:lines | Should -Contain '| Repository | Type | Default branch | Branches | Size (MB) | Last push | By | Notes |'
    }

    It 'shows the last activity of each service' {
      $section = Get-Section 'Portfolio'
      Assert-Line ($section) '^\| Code: Git push \| 2026-09-13 \(.*\) \| to web by Blake Chen \|$'
      Assert-Line ($section) '^\| Work items \| 2026-09-10 \(.*\) \| Bug 1234 \|$'
      Assert-Line ($section) '^\| Build pipelines \| 2026-09-14 \(.*\) \| web-ci \(succeeded\) \|$'
      Assert-Line ($section) '^\| Releases: deployment \| 2026-09-15 \(.*\) \| Deploy web, Release-7 to Production \(succeeded\) \|$'
      Assert-Line ($section) '^\| Test runs \| 2026-09-14 \(.*\) \| Nightly regression \(11 of 12 passed\) \|$'
      Assert-Line ($section) '^\| Artifacts: package published \| 2026-09-11 \(.*\) \| Contoso\.Core 2\.1\.0 in contoso-packages \|$'
      Assert-Line (Get-Section 'Legacy') '^\| Code: TFVC check-in \| 2026-08-01 \(.*\) \| changeset 42 by Dana Evans \|$'
    }

    It 'summarizes pipelines, and lists them when asked' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '| Enabled | 1 |'
      $section | Should -Contain '| Never run | 1 |'
      Assert-Line ($section) '^Last run: web-ci, 2026-09-14 \(.*\), succeeded\.$'
      Assert-Line ($section) '^\| old-build \| \\legacy \| Classic \| disabled \| web \|  \|  \|$'
    }

    It 'summarizes release pipelines with the last deployment, and lists them when asked' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '| Never released | 1 |'
      Assert-Line ($section) '^Last deployment: Release-7 of Deploy web to Production, 2026-09-15 \(.*\), succeeded\.$'
      Assert-Line ($section) '^\| Deploy old \| \\legacy \| disabled \|  \| 2020-01-01 \|$'
    }

    It 'reports test plans, suites, test cases, and runs' {
      $t = $script:portfolio.Tests
      $t.Count | Should -Be 2
      $t.Active | Should -Be 1
      $t.Suites | Should -Be 4
      $t.TestCases | Should -Be 15
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '| Test plans | 2 (1 active) |'
      $section | Should -Contain '| Test runs in the last 90 days | 6 |'
      $section | Should -Contain '| Release 1 | Active | 3 | 12 | 2026-08-01 | 2026-09-30 | 2026-09-02 |'
      Assert-Line ($section) '^Last test run: Nightly regression, 2026-09-14 \(.*\), 11 of 12 tests passed\.$'
    }

    It 'notices TFVC content in a Git project' {
      $script:lines | Should -Contain '| Source control | Git (TFVC content also present) |'
    }

    It 'lists wikis, test plans, service connections, and agent pools' {
      $section = Get-Section 'Portfolio'
      $section | Should -Contain '| Wikis | 1 | Portfolio.wiki (projectWiki) |'
      $section | Should -Contain '| Test plans | 2 | 1 active, 40 runs, last run 2026-09-14 |'
      $section | Should -Contain '| Service connections | 1 | azurerm |'
      $section | Should -Contain '| Agent pools available | 1 | Azure Pipelines |'
    }
  }

  Context 'degrading gracefully' {

    It 'records no warnings for the healthy project' {
      $script:portfolio.Errors.Count | Should -Be 0
      Get-Section 'Portfolio' | Should -Not -Contain '### Warnings'
    }

    It 'names the scope and quotes the server for each area it could not read' {
      $section = @(Get-Section 'Legacy')
      $from = [array]::IndexOf($section, '### Warnings')
      $warnings = @($section[$from..($section.Count - 1)] | Where-Object { $_ -like '- *' })
      $warnings.Count | Should -Be 2
      $warnings[0] | Should -Match "^- Work item counts \(Analytics\): HTTP 403 .*'Analytics \(Read\)'.*Server said: VS403527"
      $warnings[1] | Should -Match "^- Test plans: HTTP 403 .*'Test Management \(Read\)'.*Server said: TF400409"
    }

    It 'still reports what it could read in that project' {
      $script:legacy.WorkItems.TypeCount | Should -Be 2
      $script:lines | Should -Contain '| Work item types | 2 | n/a work items |'
    }

    It 'tells an empty area (0) from one it could not read (left out)' {
      $section = Get-Section 'Legacy'
      $section | Should -Contain '| Wikis | 0 |  |'
      @($section | Where-Object { $_ -like '| Test plans |*' }) | Should -BeNullOrEmpty
    }
  }
}

Describe 'Choosing which projects to assess' {

  BeforeAll { Use-FakeOrganization }

  It 'matches names without regard to case, and reports the ones it cannot find' {
    $path = Join-Path $TestDrive 'named.md'
    $r = AssessProjects -Projects ' portfolio ', 'Nope' -OutputPath $path
    @($r.Name) | Should -Be @('Portfolio')
    Get-Content $path | Should -Contain '> Not found or not visible to this PAT: Nope'
  }

  It 'reads a CSV, skipping the header, comments, and blank lines, and splitting on commas' {
    $csv = Join-Path $TestDrive 'projects.csv'
    Set-Content -Path $csv -Value @('Project', '# the ones in scope', 'Portfolio', '', '"Legacy", Portfolio')
    $r = AssessProjects -CsvPath $csv -OutputPath (Join-Path $TestDrive 'csv.md')
    @($r.Name) -join ',' | Should -Be 'Legacy,Portfolio'
  }

  It 'stops when nothing matches' {
    { AssessProjects -Projects 'Nope' -OutputPath (Join-Path $TestDrive 'none.md') } | Should -Throw 'No matching projects to assess.'
  }

  It 'stops when the CSV is missing' {
    { AssessProjects -CsvPath (Join-Path $TestDrive 'missing.csv') } | Should -Throw 'CSV file not found*'
  }
}

Describe 'Test-AdoConnection' {

  BeforeAll { Use-FakeOrganization }

  It 'shows who the token belongs to and which projects it can see' {
    Test-AdoConnection
    Should -Invoke Write-Host -ParameterFilter { $Object -eq 'Connected to contoso as Avery Park (avery@contoso.example)' }
    Should -Invoke Write-Host -ParameterFilter { $Object -eq '2 project(s) visible: Legacy, Portfolio' }
  }
}

Describe 'The default report, with Word' {

  BeforeAll {
    Use-FakeOrganization
    $script:docxFolder = Join-Path $TestDrive 'reports/docx-only'
    [void](Invoke-AdoAssessment -Organization 'contoso' -Pat 'client-pat' -Projects 'Portfolio' -ReportFolder $script:docxFolder)
  }

  It 'writes only the .docx: no Markdown, and no JSON without -SaveJson' {
    Should -Invoke Export-WordReport -Times 1 -Exactly -Scope Describe -ParameterFilter { $Path -like '*ADO-Assessment-*.docx' }
    @(Get-ChildItem -Path $script:docxFolder -Filter '*.md').Count | Should -Be 0
    @(Get-ChildItem -Path $script:docxFolder -Filter '*.json').Count | Should -Be 0
  }
}

Describe 'Running from a client file''s parameters' {

  BeforeAll {
    # Like Use-FakeOrganization, but Get-AdoPat is left as the guard that throws: the PAT must
    # come from the parameter, never from Windows Credential Manager.
    Reset-FakeAdo
    Mock Invoke-WebRequest { Invoke-FakeAdo -Uri $Uri -Headers $Headers -Method $Method }
    Mock Write-Host { }
    Mock Export-WordReport { $null }
    $script:clientFolder = Join-Path $TestDrive 'reports/contoso'
    $script:clientResults = Invoke-AdoAssessment -Organization 'contoso' -Pat 'client-pat' -Projects 'Portfolio' -ReportFolder $script:clientFolder
  }

  It 'assesses the projects asked for' {
    @($script:clientResults.Name) | Should -Be @('Portfolio')
  }

  It 'authenticates every request with the PAT passed in' {
    $expected = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':client-pat'))
    $script:FakeRequests.Count | Should -BeGreaterThan 0
    @($script:FakeRequests | Where-Object Authorization -ne $expected) | Should -BeNullOrEmpty
    @($script:FakeRequests | Where-Object Method -ne 'Get') | Should -BeNullOrEmpty
  }

  It 'falls back to the Markdown report in the client''s report folder when there is no Word' {
    @(Get-ChildItem -Path $script:clientFolder -Filter 'ADO-Assessment-*.md').Count | Should -Be 1
    @(Get-ChildItem -Path $script:clientFolder -Filter '*.json').Count | Should -Be 0
  }

  It 'does not write the PAT into the report or the JSON' {
    Get-ChildItem -Path $script:clientFolder | ForEach-Object {
      Get-Content -Path $_.FullName -Raw | Should -Not -Match 'client-pat'
    }
  }

  It 'forgets the PAT after the run' {
    $script:AdoPat | Should -BeNullOrEmpty
  }
}

Describe 'Summarizing by default' {

  BeforeAll {
    Use-FakeOrganization
    $path = Join-Path $TestDrive 'defaults.md'
    [void](AssessProjects -All -OutputPath $path)
    $script:defaultLines = @(Get-Content -Path $path -Encoding UTF8)
  }

  It 'leaves out team members, people, and the pipeline lists' {
    $script:defaultLines | Should -Contain '| Team | People | Contributors | Readers | Team admins |'
    @($script:defaultLines | Where-Object { $_ -like '| Name | Email |*' }) | Should -BeNullOrEmpty
    @($script:defaultLines | Where-Object { $_ -like '| Pipeline | Folder |*' }) | Should -BeNullOrEmpty
    @($script:defaultLines | Where-Object { $_ -like '| Release pipeline | Folder |*' }) | Should -BeNullOrEmpty
    @($script:defaultLines | Where-Object { $_ -like '| Iteration | Start |*' }) | Should -BeNullOrEmpty
  }

  It 'still summarizes them' {
    $script:defaultLines | Should -Contain '| User | 5 |'
    $script:defaultLines | Should -Contain '| Never run | 1 |'
    $script:defaultLines | Should -Contain '| Never released | 1 |'
    $script:defaultLines | Should -Contain '| Not started | 0 |'
  }

  It 'names no client when none is given' {
    @($script:defaultLines | Where-Object { $_ -like '**Client:**' }) | Should -BeNullOrEmpty
  }
}
