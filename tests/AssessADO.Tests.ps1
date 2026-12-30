##################################################################################################
# Unit tests for AssessADO.ps1.
#
# The most important thing under test is that the script is read-only. That is asserted twice:
# against the source, by walking its syntax tree, and at run time, by checking the verb of every
# request the HTTP layer sends.
#
# Every test is hermetic. Nothing here resolves a credential, reaches Azure DevOps, or writes
# outside Pester's TestDrive. tests/FakeAdo.ps1 replaces the network and credential commands with
# functions that throw, so a missing mock fails the test instead of escaping it.
##################################################################################################

BeforeAll {
  $script:scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'src/AssessADO.ps1'

  # Load the functions without running Main.
  $global:AssessAdoLoadFunctionsOnly = $true
  . $script:scriptPath
  . (Join-Path $PSScriptRoot 'FakeAdo.ps1')

  $script:source = Get-Content -Path $script:scriptPath -Raw
  $script:ast = [System.Management.Automation.Language.Parser]::ParseFile($script:scriptPath, [ref]$null, [ref]$null)

  function Get-EnclosingFunctionName($Node) {
    $p = $Node.Parent
    while ($p -and $p -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $p = $p.Parent }
    if ($p) { return $p.Name }
    return $null
  }
}

AfterAll {
  # Leave the session as we found it, or the next F5 on the script would skip Main.
  Remove-Variable -Name AssessAdoLoadFunctionsOnly -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Read-only guarantee, in the source' {

  BeforeAll {
    $webCommands = @('Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm', 'curl', 'wget', 'Start-BitsTransfer')
    $script:webCalls = @($script:ast.FindAll({
      param($n)
      $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in $webCommands
    }.GetNewClosure(), $true))
  }

  It 'makes web requests only from Invoke-AdoGet' {
    $script:webCalls.Count | Should -BeGreaterThan 0
    foreach ($call in $script:webCalls) {
      Get-EnclosingFunctionName $call | Should -Be 'Invoke-AdoGet' -Because "line $($call.Extent.StartLineNumber) makes a web request"
    }
  }

  It 'passes -Method Get, as a literal, on every web request' {
    foreach ($call in $script:webCalls) {
      $method = $call.CommandElements | Where-Object {
        $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Method'
      }
      $method | Should -Not -BeNullOrEmpty -Because "line $($call.Extent.StartLineNumber) must name its verb"
      $index = [array]::IndexOf($call.CommandElements, $method)
      $value = $call.CommandElements[$index + 1]
      $value | Should -BeOfType [System.Management.Automation.Language.StringConstantExpressionAst]
      $value.Value | Should -Be 'Get'
    }
  }

  It 'passes nothing to a web request that could carry a payload' {
    $allowed = @('Uri', 'Headers', 'Method', 'UseBasicParsing', 'ErrorAction')
    foreach ($call in $script:webCalls) {
      $names = @($call.CommandElements |
        Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
        ForEach-Object { $_.ParameterName })
      foreach ($n in $names) { $n | Should -BeIn $allowed -Because "line $($call.Extent.StartLineNumber) passes -$n" }
    }
  }

  It 'gives Invoke-AdoGet no parameter that could choose a verb or send a body' {
    $fn = $script:ast.Find({
      param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-AdoGet'
    }, $true)
    $params = @($fn.Body.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    ($params | Sort-Object) -join ',' | Should -Be 'AllPages,Raw,Uri'
  }

  It 'uses no .NET HTTP, web, or socket client, not even in the embedded C#' {
    $script:source | Should -Not -Match '\b(HttpClient|WebClient|HttpWebRequest|FtpWebRequest|TcpClient|UdpClient|Sockets?)\b'
    $script:source | Should -Not -Match '\[(System\.)?Net\.WebRequest\]'
  }

  It 'ships Main with placeholder settings, not a real organization' {
    $orgs = [regex]::Matches($script:source, 'dev\.azure\.com/([A-Za-z0-9][\w-]*)') | ForEach-Object { $_.Groups[1].Value }
    foreach ($o in $orgs) { $o | Should -Be 'YOUR-ORG' }
    $script:source | Should -Match '\$script:AdoOrgUrl = "https://dev\.azure\.com/YOUR-ORG/"'
    $script:source | Should -Match '\$script:AdoCredentialName = "YOUR-ORG-'
  }

  It 'did not run Main when the tests loaded it' {
    Get-Command AssessProjects -CommandType Function | Should -Not -BeNullOrEmpty
    $script:Assessment | Should -BeNullOrEmpty
  }
}

Describe 'Read-only guarantee, at run time' {

  BeforeEach {
    $script:Connected = $true
    $script:AdoHeaders = @{ Authorization = 'Basic fake' }
    Mock Invoke-WebRequest { New-FakeResponse @{ value = @(1) } }
  }

  It 'sends every request as a GET, with the auth header' {
    [void](Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1')
    [void](Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1' -AllPages)
    [void](Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1' -Raw)
    Should -Invoke Invoke-WebRequest -Times 3 -Exactly -ParameterFilter { $Method -eq 'Get' -and $Headers.Authorization -eq 'Basic fake' }
    Should -Invoke Invoke-WebRequest -Times 0 -Exactly -ParameterFilter { $Method -ne 'Get' }
  }
}

Describe 'Invoke-AdoGet' {

  BeforeEach {
    $script:Connected = $true
    $script:AdoHeaders = @{ Authorization = 'Basic fake' }
  }

  It 'returns the parsed body' {
    Mock Invoke-WebRequest { New-FakeResponse @{ name = 'Portfolio'; id = 'p1' } }
    $r = Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects/p1?api-version=7.1'
    $r.name | Should -Be 'Portfolio'
  }

  It 'returns the body text with -Raw' {
    Mock Invoke-WebRequest { New-FakeResponse '42' }
    Invoke-AdoGet -Uri 'https://analytics.dev.azure.com/contoso/x/$count' -Raw | Should -Be '42'
  }

  It 'follows the x-ms-continuationtoken header and concatenates the pages' {
    Mock Invoke-WebRequest -ParameterFilter { $Uri -notlike '*continuationToken=*' } {
      New-FakeResponse @{ value = @('a', 'b') } @{ 'x-ms-continuationtoken' = 'next page' }
    }
    Mock Invoke-WebRequest -ParameterFilter { $Uri -like '*&continuationToken=next%20page' } {
      New-FakeResponse @{ value = @('c') }
    }
    $r = Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1' -AllPages
    $r -join ',' | Should -Be 'a,b,c'
  }

  It 'follows a continuation token in the body, and reads "members" arrays' {
    Mock Invoke-WebRequest -ParameterFilter { $Uri -notlike '*continuationToken=*' } {
      New-FakeResponse @{ members = @('a'); continuationToken = 'tok' }
    }
    Mock Invoke-WebRequest -ParameterFilter { $Uri -like '*continuationToken=tok' } {
      New-FakeResponse @{ members = @('b'); continuationToken = $null }
    }
    $r = Invoke-AdoGet -Uri 'https://vsaex.dev.azure.com/contoso/_apis/userentitlements?api-version=7.1' -AllPages
    $r -join ',' | Should -Be 'a,b'
  }

  It 'follows an OData nextLink' {
    Mock Invoke-WebRequest -ParameterFilter { $Uri -notlike '*skiptoken*' } {
      New-FakeResponse @{ value = @('a'); '@odata.nextLink' = 'https://analytics.dev.azure.com/contoso/p/_odata/WorkItems?$skiptoken=2' }
    }
    Mock Invoke-WebRequest -ParameterFilter { $Uri -like '*skiptoken=2' } { New-FakeResponse @{ value = @('b') } }
    $r = Invoke-AdoGet -Uri 'https://analytics.dev.azure.com/contoso/p/_odata/WorkItems' -AllPages
    $r -join ',' | Should -Be 'a,b'
  }

  It 'stops a server that never stops paging' {
    Mock Invoke-WebRequest { New-FakeResponse @{ value = @(1) } @{ 'x-ms-continuationtoken' = 'again' } }
    { Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/x?api-version=7.1' -AllPages } | Should -Throw '*Paging guard*'
  }

  It 'refuses an HTML sign-in page instead of parsing it' {
    Mock Invoke-WebRequest { [pscustomobject]@{ Content = '<html>Sign in</html>'; Headers = @{ 'Content-Type' = 'text/html; charset=utf-8' } } }
    { Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1' } | Should -Throw '*HTML sign-in page*'
  }

  It 'retries once with a -preview api-version when the server asks for one' {
    Mock Invoke-WebRequest -ParameterFilter { $Uri -like '*api-version=7.1' } {
      throw (New-FakeHttpError 400 'VssInvalidPreviewVersionException: The requested version 7.1 requires -preview.')
    }
    Mock Invoke-WebRequest -ParameterFilter { $Uri -like '*api-version=7.1-preview' } { New-FakeResponse @{ ok = $true } }
    (Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/distributedtask/queues?api-version=7.1').ok | Should -BeTrue
    Should -Invoke Invoke-WebRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'Get' }
  }

  It 'rethrows any other failure' {
    Mock Invoke-WebRequest { throw (New-FakeHttpError 403 'Forbidden.') }
    { Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1' } | Should -Throw
    Should -Invoke Invoke-WebRequest -Times 1 -Exactly
  }

  It 'connects first when it has not yet, and never reads a real credential' {
    $script:Connected = $false
    $script:AdoOrgUrl = 'https://dev.azure.com/contoso/'
    Mock Get-AdoPat { 'fake-pat' }
    Mock Invoke-WebRequest { New-FakeResponse @{ ok = $true } }
    [void](Invoke-AdoGet -Uri 'https://dev.azure.com/contoso/_apis/projects?api-version=7.1')
    $expected = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':fake-pat'))
    Should -Invoke Get-AdoPat -Times 1 -Exactly
    Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Headers.Authorization -eq $expected }
  }
}

Describe 'Get-AdoSkipPaged' {

  It 'pages with $top and $skip until a short page' {
    Mock Invoke-AdoGet -ParameterFilter { $Uri -like '*$skip=0' } { [pscustomobject]@{ value = @('a', 'b') } }
    Mock Invoke-AdoGet -ParameterFilter { $Uri -like '*$skip=2' } { [pscustomobject]@{ value = @('c') } }
    $r = Get-AdoSkipPaged -Uri 'https://dev.azure.com/contoso/_apis/projects/p1/teams?api-version=7.1' -PageSize 2
    $r -join ',' | Should -Be 'a,b,c'
    Should -Invoke Invoke-AdoGet -Times 1 -Exactly -ParameterFilter { $Uri -like '*?api-version=7.1&$top=2&$skip=0' }
  }
}

Describe 'ConvertFrom-AdoJson' {

  It 'survives a property whose name is an empty string' {
    (ConvertFrom-AdoJson '{"":1,"name":"Bug"}').name | Should -Be 'Bug'
  }
}

Describe 'Organization settings' {

  It 'reads the organization from <Url>' -ForEach @(
    @{ Url = 'https://dev.azure.com/contoso/';        Org = 'contoso' }
    @{ Url = 'https://dev.azure.com/contoso';         Org = 'contoso' }
    @{ Url = ' https://contoso.visualstudio.com/ ';   Org = 'contoso' }
    @{ Url = 'contoso';                               Org = 'contoso' }
    @{ Url = ' contoso-labs ';                        Org = 'contoso-labs' }
  ) {
    $script:AdoOrgUrl = $Url
    Get-AdoOrgName | Should -Be $Org
  }

  It 'tells you to set the organization when it is <Case>' -ForEach @(
    @{ Case = 'the placeholder URL';  Url = 'https://dev.azure.com/YOUR-ORG/' }
    @{ Case = 'the placeholder name'; Url = 'YOUR-ORG' }
    @{ Case = 'empty';                Url = '' }
  ) {
    $script:AdoOrgUrl = $Url
    { Get-AdoOrgName } | Should -Throw '*No organization set*'
  }

  It 'rejects a URL that is not Azure DevOps Services' {
    $script:AdoOrgUrl = 'https://tfs.contoso.example/tfs/DefaultCollection/'
    { Get-AdoOrgName } | Should -Throw '*Unrecognized organization URL*'
  }

  It 'tells you to set the credential name when it is empty' {
    $script:AdoCredentialName = ''
    { Get-AdoCredentialName } | Should -Throw '*No PAT or credential name set*'
  }

  It 'uses a PAT passed in, and never reads Credential Manager for it' {
    # Get-AdoPat is the hermetic guard from FakeAdo.ps1 here, so reading it would throw.
    $script:AdoOrgUrl = 'contoso'
    $script:AdoPat = 'client-pat'
    try {
      Connect-Ado
    } finally {
      $script:AdoPat = $null
    }
    $expected = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(':client-pat'))
    $script:AdoHeaders.Authorization | Should -Be $expected
    $script:CoreBase | Should -Be 'https://dev.azure.com/contoso/'
  }
}

Describe 'Running with parameters' {

  It 'refuses <Case>' -ForEach @(
    @{ Case = 'no organization';         Splat = @{ Pat = 'p'; All = $true };                                     Message = '*No organization set*' }
    @{ Case = 'the placeholder';         Splat = @{ Organization = 'YOUR-ORG'; Pat = 'p'; All = $true };          Message = '*No organization set*' }
    @{ Case = 'no PAT or credential';    Splat = @{ Organization = 'contoso'; All = $true };                      Message = '*No PAT set*' }
    @{ Case = 'no scope';                Splat = @{ Organization = 'contoso'; Pat = 'p' };                        Message = '*exactly one of*' }
    @{ Case = 'two scopes';              Splat = @{ Organization = 'contoso'; Pat = 'p'; All = $true; Projects = 'A' }; Message = '*exactly one of*' }
  ) {
    Mock AssessProjects { }
    { Invoke-AdoAssessment @Splat } | Should -Throw $Message
    Should -Invoke AssessProjects -Times 0 -Exactly
  }

  It 'passes the scope on and forgets the PAT afterwards' -ForEach @(
    @{ Splat = @{ All = $true };              Filter = { $All } }
    @{ Splat = @{ Projects = 'A', 'B' };      Filter = { ($Projects -join ',') -eq 'A,B' } }
    @{ Splat = @{ CsvPath = 'projects.csv' }; Filter = { $CsvPath -eq 'projects.csv' } }
  ) {
    Mock AssessProjects { $script:PatDuringRun = $script:AdoPat }
    Invoke-AdoAssessment -Organization 'contoso' -Pat ' client-pat ' -ReportFolder 'C:\out' @Splat
    Should -Invoke AssessProjects -Times 1 -Exactly -ParameterFilter $Filter
    $script:PatDuringRun | Should -Be 'client-pat'
    $script:AdoPat | Should -BeNullOrEmpty
    $script:AdoOrgUrl | Should -Be 'contoso'
    $script:ReportFolder | Should -Be 'C:\out'
  }

  It 'only tests the connection when asked to' {
    Mock AssessProjects { }
    Mock Test-AdoConnection { }
    Invoke-AdoAssessment -Organization 'contoso' -CredentialName 'contoso-assessment-PAT' -TestConnection
    Should -Invoke Test-AdoConnection -Times 1 -Exactly
    Should -Invoke AssessProjects -Times 0 -Exactly
    $script:AdoCredentialName | Should -Be 'contoso-assessment-PAT'
  }
}

Describe 'Measure-RecentDates' {

  It 'counts dates in the last 30, 90, and 365 days, ignoring empty ones' {
    $now = Get-Date
    $m = Measure-RecentDates @($now.AddDays(-1), $now.AddDays(-45), $now.AddDays(-200), $now.AddDays(-800), $null, '')
    $m.Last30 | Should -Be 1
    $m.Last90 | Should -Be 2
    $m.Last365 | Should -Be 3
  }
}

Describe 'Report wording helpers' {

  It 'picks a or an by sound' {
    Add-Article 'Epic' | Should -Be 'an Epic'
    Add-Article 'Feature' | Should -Be 'a Feature'
    Add-Article 'User Story' | Should -Be 'a User Story'
    Add-Article 'Issue' | Should -Be 'an Issue'
  }

  It 'makes plurals of work item types' {
    Get-Plural 'User Story' | Should -Be 'User Stories'
    Get-Plural 'Bug' | Should -Be 'Bugs'
    Get-Plural 'Access' | Should -Be 'Accesses'
    Get-Plural 'Day' | Should -Be 'Days'
  }

  It 'gives iteration lengths in weeks when it can' {
    Fmt-Length 14 | Should -Be '2 weeks'
    Fmt-Length 7 | Should -Be '1 week'
    Fmt-Length 13 | Should -Be '13 days'
    Fmt-Length $null | Should -Be ''
  }

  It 'keeps the first sentence of a description, without markup' {
    Get-FirstSentence 'Tracks <b>work</b>.   Second sentence.' | Should -Be 'Tracks work.'
    Get-FirstSentence 'No full stop here' | Should -Be 'No full stop here'
    Get-FirstSentence '' | Should -Be ''
    (Get-FirstSentence ('x' * 300)).Length | Should -Be 223
  }

  It 'reads a UTC midnight date as that calendar day in any time zone' {
    ConvertTo-DayString '2028-04-05T00:00:00Z' | Should -Be '2028-04-05'
    ConvertTo-DayString ([datetime]::new(2028, 4, 5, 0, 0, 0, [DateTimeKind]::Utc)) | Should -Be '2028-04-05'
    ConvertTo-DayString $null | Should -BeNullOrEmpty
  }

  It 'matches a team''s area values the way Azure DevOps does' {
    $owned = @([pscustomobject]@{ Path = 'P\A'; IncludeChildren = $true }, [pscustomobject]@{ Path = 'P\B'; IncludeChildren = $false })
    Test-AreaOwned 'P\A' $owned | Should -BeTrue
    Test-AreaOwned 'P\A\X' $owned | Should -BeTrue
    Test-AreaOwned 'P\B' $owned | Should -BeTrue
    Test-AreaOwned 'P\B\Y' $owned | Should -BeFalse
    Test-AreaOwned 'P\AB' $owned | Should -BeFalse
  }
}

Describe 'Reading the Markdown report for Word' {

  BeforeAll {
    $md = @(
      '# Azure DevOps Project Assessment'
      ''
      '**Organization:** https://dev.azure.com/contoso  '
      '**Projects assessed:** 2'
      ''
      '> Not found or not visible to this PAT: Nope'
      ''
      '## Summary'
      ''
      '| Project | Work Items | Notes |'
      '|:--|--:|:--|'
      '| Portfolio | 552 | a \| b |'
      '| **Total** | **552** | |'
      ''
      '---'
      ''
      '## Portfolio'
      ''
      '| | |'
      '|:--|:--|'
      '| Process | Scrum |'
      ''
      '### Warnings'
      ''
      '- Test plans: HTTP 403'
      ''
      '_Generated by AssessADO.ps1._'
    ) -join "`n"
    $script:blocks = @(ConvertFrom-ReportMarkdown -Markdown $md)
  }

  It 'reads the blocks in order' {
    ($script:blocks | ForEach-Object { $_.Kind }) -join ',' |
      Should -Be 'Heading,Paragraph,Quote,Heading,Table,Break,Heading,Table,Heading,Bullet,Paragraph'
  }

  It 'keeps heading levels' {
    @($script:blocks | Where-Object Kind -eq 'Heading' | ForEach-Object { $_.Level }) -join ',' | Should -Be '1,2,2,3'
  }

  It 'keeps the lines of a paragraph, with their hard line breaks' {
    $script:blocks[1].Lines.Count | Should -Be 2
    $script:blocks[1].Lines[0] | Should -BeLike '*  '
  }

  It 'reads a table: header, rows, alignment, and escaped pipes' {
    $t = $script:blocks[4]
    $t.Header -join ',' | Should -Be 'Project,Work Items,Notes'
    $t.HasHeader | Should -BeTrue
    $t.Align -join ',' | Should -Be 'Left,Right,Left'
    $t.Rows.Count | Should -Be 2
    $t.Rows[0][2] | Should -Be 'a | b'
    $t.Rows[1][1] | Should -Be '**552**'
    $t.Rows[1][2] | Should -Be ''
  }

  It 'treats a table with an empty header as having none' {
    $t = $script:blocks[7]
    $t.HasHeader | Should -BeFalse
    $t.Rows[0] -join ',' | Should -Be 'Process,Scrum'
  }

  It 'splits **bold** runs' {
    $runs = @(Split-ReportInline '**Organization:** https://dev.azure.com/contoso')
    $runs.Count | Should -Be 2
    $runs[0].Text | Should -Be 'Organization:'
    $runs[0].Bold | Should -BeTrue
    $runs[1].Bold | Should -BeFalse
  }
}

Describe 'Client files' {

  BeforeAll {
    $script:repoRoot = Split-Path $PSScriptRoot -Parent
    $script:templatePath = Join-Path $script:repoRoot 'src/ClientTemplate.ps1'
    $script:template = Get-Content -Path $script:templatePath -Raw
  }

  It 'keeps the clients folder out of git' {
    $ignore = @(Get-Content -Path (Join-Path $script:repoRoot '.gitignore'))
    $ignore | Should -Contain 'clients/'
    @($ignore | Where-Object { $_ -like '!clients*' }) | Should -BeNullOrEmpty
  }

  It 'ships the template with placeholders, not a real organization or PAT' {
    $script:template | Should -Match "(?m)^\`$Organization = 'YOUR-ORG'\r?$"
    $script:template | Should -Match "(?m)^\`$ClientName = 'YOUR-CLIENT'\r?$"
    $script:template | Should -Match "(?m)^\`$Pat = ''\r?$"
    $script:template | Should -Match "(?m)^\`$CredentialName = ''\r?$"
  }

  It 'parses, and runs AssessADO.ps1 with parameters it accepts' {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:templatePath, [ref]$null, [ref]$errors)
    $errors | Should -BeNullOrEmpty
    $script:template | Should -Match "src\\AssessADO\.ps1"
    $accepted = @($script:ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    $keys = [regex]::Matches($script:template, '(?m)^\s+(\w+)\s+= ') | ForEach-Object { $_.Groups[1].Value }
    $keys += [regex]::Matches($script:template, '\$arguments\.(\w+)') | ForEach-Object { $_.Groups[1].Value }
    $keys += [regex]::Match($script:template, "foreach \(\`$switch in ([^)]+)\)").Groups[1].Value -split ',' | ForEach-Object { $_.Trim(" '") }
    $keys | Should -Contain 'ShowIterations'
    foreach ($k in $keys) { $k | Should -BeIn $accepted }
  }
}

Describe 'Identity helpers' {

  It 'classifies <Descriptor> as <Kind>' -ForEach @(
    @{ Descriptor = 'vssgp.x'; Kind = 'ADO group';             IsGroup = $true }
    @{ Descriptor = 'aadgp.x'; Kind = 'Entra group';           IsGroup = $true }
    @{ Descriptor = 'aad.x';   Kind = 'User';                  IsGroup = $false }
    @{ Descriptor = 'msa.x';   Kind = 'User (MSA)';            IsGroup = $false }
    @{ Descriptor = 'aadsp.x'; Kind = 'Service principal';     IsGroup = $false }
    @{ Descriptor = 'svc.x';   Kind = 'Service account';       IsGroup = $false }
    @{ Descriptor = 'bnd.x';   Kind = 'User (invite pending)'; IsGroup = $false }
    @{ Descriptor = 'xyz.x';   Kind = 'Other';                 IsGroup = $false }
  ) {
    Get-SubjectKind $Descriptor | Should -Be $Kind
    Test-IsGroupDescriptor $Descriptor | Should -Be $IsGroup
  }

  It 'shows a subject Graph cannot resolve by its descriptor' {
    $script:SubjectCache = @{}
    Mock Invoke-AdoGet { throw (New-FakeHttpError 404 'Not found.') }
    (Get-AdoSubject 'aad.ghost').displayName | Should -Be '(unresolved aad.ghost)'
  }
}

Describe 'Expand-AdoGroup' {

  BeforeEach {
    $script:ExpandCache = @{}
    Mock Invoke-AdoGet -ParameterFilter { $Uri -like '*memberships/vssgp.root?*' } {
      @(@{ memberDescriptor = 'aad.a' }, @{ memberDescriptor = 'aadgp.child' }, @{ memberDescriptor = 'vssgp.locked' })
    }
    # The child group contains the root again: a cycle must not loop.
    Mock Invoke-AdoGet -ParameterFilter { $Uri -like '*memberships/aadgp.child?*' } {
      @(@{ memberDescriptor = 'aad.b' }, @{ memberDescriptor = 'AAD.A' }, @{ memberDescriptor = 'vssgp.root' })
    }
    Mock Invoke-AdoGet -ParameterFilter { $Uri -like '*memberships/vssgp.locked?*' } { throw (New-FakeHttpError 403 'Denied.') }
  }

  It 'counts distinct people through nested groups, ignoring case and cycles' {
    $r = Expand-AdoGroup -Descriptor 'vssgp.root'
    @($r.Users | Sort-Object) -join ',' | Should -Be 'aad.a,aad.b'
    @($r.Groups) -join ',' | Should -Be 'aadgp.child,vssgp.locked'
  }

  It 'lists a nested group it could not expand, so the count reads as a floor' {
    @((Expand-AdoGroup -Descriptor 'vssgp.root').Unexpanded) | Should -Be @('vssgp.locked')
  }

  It 'expands each group once per run' {
    [void](Expand-AdoGroup -Descriptor 'vssgp.root')
    [void](Expand-AdoGroup -Descriptor 'vssgp.root')
    Should -Invoke Invoke-AdoGet -Times 1 -Exactly -ParameterFilter { $Uri -like '*memberships/vssgp.root?*' }
  }
}

Describe 'Invoke-Collector' {

  BeforeEach {
    Mock Write-Host { }
    $script:project = [pscustomobject]@{ Errors = New-Object System.Collections.Generic.List[string] }
  }

  It 'returns what the collector returns' {
    Invoke-Collector -Name 'Repos' -Scope 'Code (Read)' -Project $script:project -Script { 'ok' } | Should -Be 'ok'
    $script:project.Errors.Count | Should -Be 0
  }

  It 'turns a 403 into a warning naming the scope and quoting the server, and carries on' {
    $r = Invoke-Collector -Name 'Test plans' -Scope 'Test Management (Read)' -Project $script:project -Script {
      throw (New-FakeHttpError 403 'TF400409: You do not have licensing rights.')
    }
    $r | Should -BeNullOrEmpty
    $script:project.Errors[0] | Should -BeLike "Test plans: HTTP 403 (forbidden). Either the PAT lacks the 'Test Management (Read)' scope*Server said: TF400409: You do not have licensing rights."
  }

  It 'explains a 401 as a missing, expired, or under-scoped PAT' {
    [void](Invoke-Collector -Name 'Repos' -Scope 'Code (Read)' -Project $script:project -Script { throw (New-FakeHttpError 401 $null) })
    $script:project.Errors[0] | Should -Be "Repos: HTTP 401 (unauthorized). The PAT is missing, expired, or lacks the 'Code (Read)' scope."
  }

  It 'records a failure that is not HTTP as it is' {
    [void](Invoke-Collector -Name 'Repos' -Scope 'Code (Read)' -Project $script:project -Script { throw 'boom' })
    $script:project.Errors[0] | Should -Be 'Repos: boom'
  }
}

Describe 'Report formatting helpers' {

  It 'escapes pipes and flattens line breaks in table cells' {
    MdCell "a|b`r`nc " | Should -Be 'a\|b c'
    MdCell $null | Should -Be ''
  }

  It 'formats dates, and passes through what is not a date' {
    Fmt-Date '2026-03-04T12:00:00Z' | Should -Be '2026-03-04'
    Fmt-Date $null | Should -Be ''
    Fmt-Date 'not a date' | Should -Be 'not a date'
  }

  It 'shows a missing number as n/a, and zero as 0' {
    Fmt-Num $null | Should -Be 'n/a'
    Fmt-Num 0 | Should -Be '0'
  }

  It 'describes <Days> days ago as "<Text>"' -ForEach @(
    @{ Days = 0.1; Text = 'today' }
    @{ Days = 10;  Text = '10 d ago' }
    @{ Days = 90;  Text = '3 mo ago' }
    @{ Days = 730; Text = '2 yr ago' }
  ) {
    Fmt-Age ((Get-Date).AddDays(-$Days)) | Should -Be $Text
  }

  It 'truncates long name lists with a count of the rest' {
    Join-Names @('a', 'b', 'c') 2 | Should -Be 'a, b (+1 more)'
    Join-Names @('a|b', $null, '') | Should -Be 'a\|b'
    Join-Names @() | Should -Be ''
  }

  It 'coalesces to the first value that is neither null nor empty, keeping zero' {
    Coalesce $null '' 'x' | Should -Be 'x'
    Coalesce 0 'x' | Should -Be 0
    Coalesce $null '' | Should -BeNullOrEmpty
  }

  It 'translates project states' {
    ConvertTo-ProjectStateText 'wellFormed' | Should -Be 'Active'
    ConvertTo-ProjectStateText 'somethingNew' | Should -Be 'somethingNew'
  }

  It 'counts classification nodes, root included' {
    $tree = [pscustomobject]@{ children = @([pscustomobject]@{ children = @([pscustomobject]@{}, [pscustomobject]@{}) }, [pscustomobject]@{}) }
    Measure-ClassificationNodes $tree | Should -Be 5
  }
}

Describe 'How each team works' {

  It 'reads <Share> of 20 items in a sprint, with limits <Limits>, as "<Text>"' -ForEach @(
    @{ Share = 14; Limits = @(5, 5); Text = 'sprints' }
    @{ Share = 6;  Limits = @(0, 0); Text = 'continuous flow' }
    @{ Share = 6;  Limits = @(3, 5); Text = 'continuous flow, with WIP limits' }
    @{ Share = 14; Limits = @(999);  Text = 'sprints' }
    @{ Share = 10; Limits = $null;   Text = 'mixed' }
  ) {
    Get-TeamWorkStyle ([pscustomobject]@{ Done = 20; InSprint = $Share; WipLimits = $Limits }) | Should -Be $Text
  }

  It 'does not judge a team with few finished items' {
    Get-TeamWorkStyle ([pscustomobject]@{ Done = 9; InSprint = 9; WipLimits = $null }) | Should -Be 'too few items to tell'
  }

  It 'takes the median, and none of nothing' {
    Get-MedianValue @(9, 1, 2) | Should -Be 2
    Get-MedianValue @(4, 1, 2, 9) | Should -Be 3
    Get-MedianValue @() | Should -BeNullOrEmpty
  }

  It 'drops only the estimate field Analytics refuses' {
    $script:AnalyticsBase = 'https://analytics.dev.azure.com/contoso/'
    Mock Invoke-AdoGet {
      if ($Uri -match ',Size') { throw (New-FakeHttpError 400 "VS403522: The property 'Size' is not available on the specified Project(s).") }
      [pscustomobject]@{ WorkItemId = 1; WorkItemType = 'User Story'; StoryPoints = 5; CompletedDate = (Get-Date).AddDays(-2).ToString('o')
        Area = [pscustomobject]@{ AreaPath = 'P' }; Iteration = [pscustomobject]@{ IterationPath = 'P' } }
    }
    $team = [pscustomobject]@{ Name = 'Red'; AreaField = 'System.AreaPath'; Areas = @([pscustomobject]@{ Path = 'P'; IncludeChildren = $true }); Iterations = @(); BugsBehavior = 'off'; Board = $null }
    $work = Get-ProjectTeamWork ([pscustomobject]@{ name = 'P' }) ([pscustomobject]@{
        WorkItems = [pscustomobject]@{ ByArea = @(); Iterations = @() }
        TeamSetup = [pscustomobject]@{ Teams = @($team); BugTypes = @('Bug'); BacklogLevels = @([pscustomobject]@{ Kind = 'requirement'; Types = @('User Story') }) } })
    $work.Teams[0].Estimated | Should -Be 1
    $work.Teams[0].TasksWithHours | Should -Be 0
    Should -Invoke Invoke-AdoGet -Times 2 -Exactly
  }

  It 'says so when parents in other projects cannot be read' {
    $levels = @([pscustomobject]@{ Id = 'Microsoft.F'; Name = 'Features'; Kind = 'portfolio'; Types = @('Feature'); Visible = $true; VisibleTeams = 1 }, [pscustomobject]@{ Id = 'Microsoft.R'; Name = 'Stories'; Kind = 'requirement'; Types = @('User Story'); Visible = $true; VisibleTeams = 1 })
    $project = [pscustomobject]@{ TeamSetup = [pscustomobject]@{ Teams = @(); BacklogLevels = $levels }
        WorkItems = [pscustomobject]@{ ParentsEverywhere = $false; ByParent = @([pscustomobject]@{ Type = 'User Story'; ParentType = ''; Count = 9; Elsewhere = $false }) } }
    $notes = Get-PracticeNotes $project
    ($notes -join "`n") | Should -BeLike '*none of the 9 User Stories has a Feature as parent. Parents in other projects could not be read*'
    $project.WorkItems | Add-Member ParentsUnseen @([pscustomobject]@{ Type = 'User Story'; Count = 1200 })
    (Get-PracticeNotes $project) -join "`n" | Should -BeLike '*probably in another project: 1,200 User Stories.'
    $project.WorkItems.ParentsUnseen = @()
    (Get-PracticeNotes $project) -join "`n" | Should -BeLike '*has a Feature as parent.'
  }

  Context 'teams that share an area' {

    BeforeAll {
      $script:AnalyticsBase = 'https://analytics.dev.azure.com/contoso/'
      $day = { param($n) (Get-Date).Date.AddDays($n).ToString('yyyy-MM-dd') }
      $sprints = 'Red', 'Blue' | ForEach-Object { [pscustomobject]@{ Path = "P\S1\$_"; Start = (& $day -10); Finish = (& $day 3); Days = 14 } }
      $newTeam = { param($Name, $Iteration, $Bugs) [pscustomobject]@{ Name = $Name; AreaField = 'System.AreaPath'; Areas = @([pscustomobject]@{ Path = 'P'; IncludeChildren = $true })
          Iterations = @($Iteration); BugsBehavior = $Bugs; Capacity = $null; Board = $null } }
      $script:sharedProject = [pscustomobject]@{
        WorkItems = [pscustomobject]@{ ByArea = @(); Iterations = $sprints }
        TeamSetup = [pscustomobject]@{
          Teams = @((& $newTeam 'Red' $sprints[0] 'asRequirements'), (& $newTeam 'Blue' $sprints[1] 'asTasks')); BugTypes = @('Bug')
          BacklogLevels = @([pscustomobject]@{ Kind = 'requirement'; Types = @("Dev's Story") }, [pscustomobject]@{ Kind = 'task'; Types = @('Task') })
        }
      }
      $item = { param($Id, $Type, $Path) [pscustomobject]@{ WorkItemId = $Id; WorkItemType = $Type; CompletedDate = (Get-Date).AddDays(-2).ToString('o')
          Area = [pscustomobject]@{ AreaPath = 'P\X' }; Iteration = [pscustomobject]@{ IterationPath = $Path } } }
      $script:sharedItems = @((& $item 1 "Dev's Story" 'P\S1\Red'), (& $item 2 "Dev's Story" 'P'), (& $item 3 'Bug' 'P\S1\Blue'), (& $item 4 'Bug' 'P\S1\Red'))
      # Refuses the estimate fields, as an organization without one of them would.
      Mock Invoke-AdoGet { if ($Uri -like '*StoryPoints*') { throw 'no such field' }; $script:sharedItems }
      $script:work = Get-ProjectTeamWork ([pscustomobject]@{ name = 'P' }) $script:sharedProject
    }

    It 'tells them apart by the sprints each selected, and keeps the rest apart' {
      $red, $blue = $script:work.Teams
      $red.Done, $red.InSprint, $red.OnTime, $red.Shared | Should -Be @(2, 2, 2, 0)
      $blue.Done, $blue.InSprint, $blue.Shared | Should -Be @(0, 0, 0)      # its bugs are tracked as tasks
      $script:work.Unassigned.Done | Should -Be 1
      Get-TeamWorkLines $script:work | Should -Contain '| *No one team* | 1 | 0% |  | 0% | n/a | 0 | n/a |  | 0 |'
    }

    It 'still counts the items when the estimate fields are refused' {
      $script:work.Teams[0].Estimated | Should -BeNullOrEmpty
      Get-TeamWorkLines $script:work | Should -Contain '| Red | 2 | 100% | 100% | 0% | n/a | 0 | n/a |  | 0 |'
      Should -Invoke Invoke-AdoGet -Times 2 -Exactly -Scope Context
      Should -Invoke Invoke-AdoGet -Scope Context -ParameterFilter { $Uri -match "Dev(''|%27%27)s%20Story" -and $Uri.Length -lt 3000 }
    }

    It 'counts an item for each team that selected its sprint, and says so' {
      $script:sharedProject.TeamSetup.Teams[1].Iterations = $script:sharedProject.TeamSetup.Teams[0].Iterations
      $both = Get-ProjectTeamWork ([pscustomobject]@{ name = 'P' }) $script:sharedProject
      (Get-TeamWorkLines $both) -join "`n" | Should -BeLike '*count for each of them: Red (100%), Blue (100%)*'
    }
  }
}

Describe 'Sprint goals from the Sprint Goal extension' {

  BeforeEach {
    $script:SprintGoalCache = $null
    $script:ExtensionBase = 'https://extmgmt.dev.azure.com/contoso/'
    Mock Write-Host { }
  }

  It 'builds the key the extension uses' {
    Get-SprintGoalKey '11111111-2222-3333-4444-555555555555' 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee' | Should -Be 'sprintConfig.11111111-2222-3aaaaaaaa-bbbb-c'
  }

  It 'is <State> when the extension list gives <List> and the saved goals give <Docs>' -ForEach @(
    @{ List = 'none'; Docs = 'none'; State = 'notInstalled' }
    @{ List = 'on';   Docs = 404;    State = 'installed' }
    @{ List = 'off';  Docs = 'none'; State = 'disabled' }
    @{ List = 'on';   Docs = 401;    State = 'notReadable' }
    @{ List = 401;    Docs = 'none'; State = 'installed' }
    @{ List = 401;    Docs = 404;    State = 'notReadable' }
    @{ List = 401;    Docs = 401;    State = 'notReadable' }
  ) {
    Mock Invoke-AdoGet {
      $answer = if ($Uri -like '*/Documents*') { $Docs } else { $List }
      if ($answer -is [int]) { throw (New-FakeHttpError $answer 'refused') }
      # One unit, as the real function returns its list, with another extension or setting first.
      $list = @([pscustomobject]@{ publisherId = 'ms'; extensionId = 'other'; id = 'other'; installState = [pscustomobject]@{ flags = 'disabled' } })
      if ($answer -ne 'none') { $list += [pscustomobject]@{ publisherId = 'keesschollaart'; extensionId = 'sprint-goal'; installState = [pscustomobject]@{ flags = $(if ($answer -eq 'off') { 'disabled, trusted' } else { 'none' }) } } }
      return , $list
    }
    (Get-AdoSprintGoals).State | Should -Be $State
    [void](Get-AdoSprintGoals)
    Should -Invoke Invoke-AdoGet -Times $(if ($State -eq 'notInstalled') { 1 } else { 2 }) -Exactly      # cached
  }

  It 'words the note for <State>' -ForEach @(
    @{ State = 'notInstalled'; Goals = $null; Text = '*The Sprint Goal extension is not installed*' }
    @{ State = 'notReadable';  Goals = $null; Text = '*n/a. The token could not read*' }
    @{ State = 'disabled';     Goals = @{ Checked = 6; Set = 0; Achieved = 0; Current = $false }; Text = '*installed but disabled, but no team with recent sprints (1) saved a goal*' }
  ) {
    $team = [pscustomobject]@{ Name = 'Red'; Goals = $(if ($Goals) { [pscustomobject]$Goals }); Iterations = @() }
    $notes = Get-PracticeNotes ([pscustomobject]@{ WorkItems = $null; TeamSetup = [pscustomobject]@{ Teams = @($team); BacklogLevels = @(); SprintGoals = $State } })
    ($notes -join "`n") | Should -BeLike $Text
  }
}
