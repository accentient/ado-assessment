##################################################################################################
# Tests for the anonymized report (-AnonymizedReport), which goes to an AI and so must never hold
# a client's name. A full run against the fake organization in tests/FakeAdo.ps1, then the alias
# helpers and the leak check on their own.
##################################################################################################

BeforeAll {
  $script:scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'src/AssessADO.ps1'
  $global:AssessAdoLoadFunctionsOnly = $true
  . $script:scriptPath
  . (Join-Path $PSScriptRoot 'FakeAdo.ps1')

  function Use-FakeOrganization {
    $script:AdoOrgUrl = 'https://dev.azure.com/contoso/'
    $script:AdoCredentialName = 'contoso-assessment-PAT'
    Reset-FakeAdo
    Mock Get-AdoPat { 'fake-pat' }
    Mock Invoke-WebRequest { Invoke-FakeAdo -Uri $Uri -Headers $Headers -Method $Method }
    Mock Write-Host { }
    Mock Export-WordReport { $Path }
  }

  function New-AliasBook {
    @{ Maps = @{}; Names = (New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)) }
  }
}

AfterAll {
  Remove-Variable -Name AssessAdoLoadFunctionsOnly -Scope Global -ErrorAction SilentlyContinue
}

Describe 'The anonymized report' {

  BeforeAll {
    Use-FakeOrganization
    $script:folder = Join-Path $TestDrive 'anonymized'
    # Every list switched on, to check that the anonymized report still only summarizes.
    $script:results = Invoke-AdoAssessment -Organization 'contoso' -Pat 'client-pat' -All -ReportFolder $script:folder -ClientName 'Fabrikam Ltd' `
      -ShowMembers -ShowPeople -ShowPipelines -ShowReleasePipelines -ShowIterations -AnonymizedReport
    $script:files = @(Get-ChildItem -Path $script:folder)
    $script:text = if ($script:files) { Get-Content -Path $script:files[0].FullName -Raw -Encoding UTF8 }
    $script:lines = @($script:text -split '\r?\n')
  }

  It 'is written next to the Word report, named for the date and time' {
    $script:files.Count | Should -Be 1
    $script:files[0].Name | Should -Match '^ADO-Assessment-Anonymized-\d{8}-\d{4}\.md$'
  }

  It 'holds no name from the organization' {
    foreach ($name in 'contoso', 'fabrikam', 'Portfolio Team', 'Portfolio\', '$/Legacy', 'Avery', 'Blake', 'Chen', 'Evans', 'ghost', 'aad.', '@', 'client-pat',
      'Offshore Contractors', 'Release Approvers', 'R1', 'S2', 'Code Review (', 'web', 'archive', 'Deploy web', 'Release-7', 'Release 0', 'Nightly regression',
      'org-feed', 'left-pad', 'shared-lib', 'azure-prod', 'Bug 1234', 'dev.azure.com', 'VS403527', 'TF400409', 'pay by phone', 'Strategy', 'Portfolio planning') {
      $script:text.IndexOf($name, [StringComparison]::OrdinalIgnoreCase) | Should -Be -1 -Because "'$name' is the client's"
    }
  }

  It 'starts with instructions for the AI' {
    $script:lines[0] | Should -Be '# Azure DevOps assessment, anonymized, for an AI opinion'
    foreach ($heading in 'How the teams are working', 'Concerns', 'Improvement ideas') { $script:text | Should -BeLike "*`*`*$heading`*`*:*" }
  }

  It 'keeps the numbers, dates, and Azure DevOps'' own terms' {
    $script:lines | Should -Contain '| Bug | n/a | 30 | 30 |'
    $script:lines | Should -Contain '| Product Backlog Item | 100 | 20 | **120** |'
    $script:lines | Should -Contain '| Contributors | 4 | 2 |  |'
    $script:lines | Should -Contain '- **Parent links:** 60 of 120 Product Backlog Items (50%) have an Epic as parent, 20 of them in another project; all 400 Tasks have a Product Backlog Item as parent.'
    $script:text | Should -Match '(?m)^\| Test plan 2 \(release\) \| Inactive \| 1 \| 3 \| 2026-01-01 \| 2026-03-31 \| 2026-04-01 \|'
  }

  It 'uses the same alias for a name everywhere, with a generic hint where one fits' {
    $script:lines | Should -Contain '| Project 2\Area 1 | Team 1 | 520 |'
    $script:lines | Should -Contain '| Area path | Team 1 |'
    $script:lines | Should -Contain '| Type | Team 1 | No team | Project |'
    $script:lines | Should -Contain '| Team 1 (default) | 3 | 3 | 0 | Person 2 |'
    $script:text | Should -Match 'Group \d+ \(approval\) \* \| 1 \| 1 \| Group \d+ \(contractors\) \|'
    $script:lines | Should -Contain '- **Boards:** every team has added or renamed columns on the Backlog items board (Column 1 (review)).'
  }

  It 'shows how each team works, and asks the AI to judge it' {
    $script:lines | Should -Contain '| Team 1 | sprints, with WIP limits | 2 weeks | 1 of 2, 1 marked achieved | 1 of 2 | 3 | 1 |'
    $script:lines | Should -Contain '| Team 1 | 12 | 75% | 89% | 50% | 75% | 6 | 50% | 6.5 days | 1 |'
    $script:text | Should -BeLike '*`*`*How each team works`*`*: a table with one row per team*'
  }

  It 'says whether teams save sprint goals' {
    $script:lines | Should -Contain '- **Sprint goals:** The Sprint Goal extension is installed. Teams that saved a goal in the last 180 days: 1 of the 1 with sprints; with a goal for the sprint in progress: 0 of 1.'
  }

  It 'says which areas could not be read, without quoting the server' {
    $script:lines | Should -Contain '- Work item counts (Analytics): could not be read in full (HTTP 403).'
    $script:lines | Should -Contain '- Test plans: could not be read in full (HTTP 403).'
  }

  It 'tells none from not readable, like the full report' {
    $script:lines | Should -Contain '| Wikis | 0 |  |'
    $script:lines | Should -Contain '| Work item types | 2 | n/a work items |'
  }

  It 'leaves the results and the full report as they were' {
    $portfolio = $script:results | Where-Object Name -eq 'Portfolio'
    $portfolio.Security.Teams[0].Name | Should -Be 'Portfolio Team'
    Should -Invoke Export-WordReport -Times 1 -Exactly -Scope Describe -ParameterFilter { $Markdown -match 'Avery Park' -and $ClientName -eq 'Fabrikam Ltd' }
  }
}

Describe 'Turning the anonymized report on and off' {

  BeforeAll { Use-FakeOrganization }

  It 'is off unless asked for' {
    $folder = Join-Path $TestDrive 'off'
    [void](Invoke-AdoAssessment -Organization 'contoso' -Pat 'client-pat' -Projects 'Portfolio' -ReportFolder $folder)
    @(Get-ChildItem -Path $folder).Count | Should -Be 0
  }

  It 'writes nothing, but finishes the run, when a real name gets through' {
    $folder = Join-Path $TestDrive 'leak'
    Mock Get-AliasHint { 'Zanzibar' }
    $r = Invoke-AdoAssessment -Organization 'contoso' -Pat 'client-pat' -Projects 'Portfolio' -ReportFolder $folder -AnonymizedReport
    @($r).Count | Should -Be 1
    @(Get-ChildItem -Path $folder).Count | Should -Be 0
    Should -Invoke Write-Host -ParameterFilter { $Object -like '*Anonymized report not written*Zanzibar*' }
  }
}

Describe 'Aliases' {

  It 'hints that "<Name>" is about "<Hint>"' -ForEach @(
    @{ Name = 'Testing Team'; Hint = 'testing' }
    @{ Name = 'TestingTeam'; Hint = 'testing' }
    @{ Name = 'QA_Crew'; Hint = 'testing' }
    @{ Name = 'DevOps'; Hint = 'devops' }
    @{ Name = 'R12 Dry Run'; Hint = 'dry run' }
    @{ Name = 'R12 Formal'; Hint = 'formal' }
    @{ Name = 'R12 Post-Formal'; Hint = 'post formal' }
    @{ Name = 'Compliance Control'; Hint = 'compliance' }
    @{ Name = 'Contest'; Hint = '' }
    @{ Name = 'Zanzibar'; Hint = '' }
  ) {
    Get-AliasHint $Name | Should -Be $Hint
  }

  It 'gives a name one alias, whatever its case, and separate ones by key' {
    $book = New-AliasBook
    Get-NameAlias $book 'Team' 'Red' 'P1|Red' | Should -Be 'Team 1'
    Get-NameAlias $book 'Team' 'RED' 'p1|RED' | Should -Be 'Team 1'
    Get-NameAlias $book 'Team' 'Red' 'P2|Red' | Should -Be 'Team 2'
    Get-NameAlias $book 'Team' '' | Should -Be ''
  }

  It 'leaves out a hint that only repeats the kind' {
    Get-NameAlias (New-AliasBook) 'Release pipeline' 'Deploy web' | Should -Be 'Release pipeline 1'
  }

  It 'keeps the shape of a path' {
    $book = New-AliasBook
    Get-PathAlias $book 'Area' 'P\Red\QA' 'P' | Should -Be 'Project 1\Area 1\Area 2 (testing)'
    Get-PathAlias $book 'Area' 'P\Red' 'P' | Should -Be 'Project 1\Area 1'
    Get-PathAlias $book 'Area' 'P\Blue\QA' 'P' | Should -Be 'Project 1\Area 3\Area 4 (testing)'
  }

  It 'replaces a value outside the known ones' {
    Select-Known 'git' @('Git', 'Tfvc') | Should -BeExactly 'Git'
    Select-Known 'Zanzibar' @('Git', 'Tfvc') | Should -Be 'other'
  }
}

Describe 'Find-AnonymizedLeak' {

  It 'passes text made of the report''s own words, numbers, and dates' {
    Find-AnonymizedLeak -Text '| Team 4 (testing) | 97,123 | 2026-09-01 (3 mo ago) | 2 weeks |' -Names @('Zanzibar') | Should -BeNullOrEmpty
  }

  It 'finds a word the report never uses, listed as a name or not' {
    Find-AnonymizedLeak -Text '| Team 4 | Zanzibar |' -Names @() | Should -Be 'Zanzibar'
    Find-AnonymizedLeak -Text '| R39 |' -Names @() | Should -Be 'R39'
  }

  It 'finds a real name made only of words the report uses' {
    Find-AnonymizedLeak -Text '| Formal Mobile Support |' -Names @('formal mobile support') | Should -Be 'formal mobile support'
  }

  It 'is not tripped by a real name that looks like an alias or a report heading' {
    Find-AnonymizedLeak -Text '| Team 4 | Security groups |' -Names @('Team 4', 'Security groups', 'Task') | Should -BeNullOrEmpty
  }
}
