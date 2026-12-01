# ============================================================
# DCAtoPLM - EXTRACAO DE PDFs DO TEAMCENTER EM LOTE
# ============================================================
# Baixa os PDFs de Items do Teamcenter a partir de uma lista de
# codigos (codigo exato do Item).
#
# Reaproveita os modulos do DCAtoPLM:
#   - Connect-Teamcenter (login, ambiente e assemblies)
#   - Find-DcaTeamcenterItemBySavedQuery (busca por Item ID)
#   - Get-TeamcenterRevision (revisao do Item)
#   - Show-DcaTeamcenterRevisionDatasets (Datasets da revisao)
#
# So le o Teamcenter; nada e criado, alterado ou removido.
#
# Uso:
#   .\export_dcaPdfFromTeamcenter.ps1 -Diagnose -Codes "1000359-2"
#   .\export_dcaPdfFromTeamcenter.ps1 -Codes "1000359-2,1003649-1"
#   .\export_dcaPdfFromTeamcenter.ps1 -CodesFile codigos.txt -Environment Teste -Details
#
# Colocar este arquivo na raiz do DCAtoPLM (ao lado do .env).
# Rodar FORA do servidor do volume (PERTO30-NOVO).
# ============================================================
param(
  # Codigos separados por virgula, ponto e virgula ou quebra de linha.
  [string]$Codes,

  # Arquivo texto com um codigo por linha.
  [string]$CodesFile,

  # Pasta de saida. Padrao: Documentos\.PDF Importados (ou DCA_EXPORT_FOLDER do .env).
  [string]$OutputFolder,

  # Sobrescreve DCA_TC_ENV do .env nesta execucao.
  [ValidateSet("", "Teste", "Processo")]
  [string]$Environment = "",

  # Nao baixa nada: mostra o que o Teamcenter retorna e as assinaturas do FMS.
  [switch]$Diagnose,

  # Exibe diagnosticos adicionais e o tempo total.
  [switch]$Details
)

$ErrorActionPreference = "Stop"
$clock = [System.Diagnostics.Stopwatch]::StartNew()

# ============================================================
# CONFIGURACAO (.env)
# ============================================================
function Import-DcaEnvironmentFile {
  param([Parameter(Mandatory)][string]$FilePath)

  if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
    throw "Arquivo de configuracao nao encontrado: '$FilePath'."
  }

  foreach ($lineText in Get-Content -LiteralPath $FilePath -Encoding UTF8) {
    $line = ([string]$lineText).Trim()
    if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith("#")) { continue }

    $separator = $line.IndexOf("=")
    if ($separator -le 0) { continue }

    $name = $line.Substring(0, $separator).Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { continue }

    $value = $line.Substring($separator + 1).Trim()
    [System.Environment]::SetEnvironmentVariable($name, $value, [System.EnvironmentVariableTarget]::Process)
  }
}

Import-DcaEnvironmentFile -FilePath (Join-Path -Path $PSScriptRoot -ChildPath ".env")

if (-not [string]::IsNullOrWhiteSpace($Environment)) {
  [System.Environment]::SetEnvironmentVariable("DCA_TC_ENV", $Environment, [System.EnvironmentVariableTarget]::Process)
}

if ([string]::IsNullOrWhiteSpace($OutputFolder)) { $OutputFolder = ([string]$env:DCA_EXPORT_FOLDER).Trim() }
if ([string]::IsNullOrWhiteSpace($OutputFolder)) {
  # Pasta padrao: Documentos do usuario\.PDF Importados
  $documentsFolder = [System.Environment]::GetFolderPath("MyDocuments")
  $OutputFolder = Join-Path -Path $documentsFolder -ChildPath ".PDF Importados"
}

try {
  [Console]::InputEncoding = [System.Text.Encoding]::UTF8
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
}
catch { }

# ============================================================
# MODULOS DO DCAtoPLM
# ============================================================
$functionFiles = @(
  "functions\output_functions.ps1",
  "functions\teamcenter_modules\teamcenter_state.ps1",
  "functions\teamcenter_modules\teamcenter_connections.ps1",
  "functions\teamcenter_modules\teamcenter_query_properties.ps1",
  "functions\teamcenter_modules\teamcenter_item_lookup.ps1",
  "functions\teamcenter_modules\teamcenter_dataset.ps1"
)

foreach ($functionRelativePath in $functionFiles) {
  $functionFilePath = Join-Path -Path $PSScriptRoot -ChildPath $functionRelativePath

  if (-not (Test-Path -LiteralPath $functionFilePath -PathType Leaf)) {
    Write-Host "Algo deu errado: arquivo de funcoes nao encontrado:" -ForegroundColor Red
    Write-Host $functionFilePath -ForegroundColor Red
    exit 1
  }

  . $functionFilePath
}

$requiredFunctions = @(
  "Write-Section", "Write-Info", "Write-Success", "Write-Warn", "Write-Failure",
  "Connect-Teamcenter", "Get-TeamcenterConnection", "Get-TeamcenterRevision",
  "Get-TeamcenterModelPropertyText", "Find-DcaTeamcenterItemBySavedQuery",
  "Get-DcaTeamcenterBaseObject", "Show-DcaTeamcenterRevisionDatasets",
  "Update-DcaModelObjectProperties", "Get-DcaModelObjectUid"
)

$missingFunctions = @(
  $requiredFunctions | Where-Object { $null -eq (Get-Command -Name $_ -CommandType Function -ErrorAction SilentlyContinue) }
)

if ($missingFunctions.Count -gt 0) {
  Write-Host "Algo deu errado: funcoes obrigatorias nao foram carregadas:" -ForegroundColor Red
  foreach ($missingFunction in $missingFunctions) { Write-Host "  - $missingFunction" -ForegroundColor Red }
  exit 1
}

# ============================================================
# FUNCOES DE APOIO
# ============================================================
$script:DcaFmsUtility = $null
$script:DcaFmsDiagnosticShown = $false

# Procura um tipo em todos os assemblies ja carregados.
function Get-DcaLoadedType {
  param([Parameter(Mandatory)][string]$TypeName)

  foreach ($assembly in [System.AppDomain]::CurrentDomain.GetAssemblies()) {
    try {
      $type = $assembly.GetType($TypeName, $false, $false)
      if ($null -ne $type) { return $type }
    }
    catch { }
  }

  return $null
}

function Get-DcaSafeFileName {
  param([Parameter(Mandatory)][string]$Name)

  $safe = ($Name -replace '[\\/:*?"<>|]', '_').Trim().TrimEnd(".", " ")
  if ([string]::IsNullOrWhiteSpace($safe)) { throw "O nome do arquivo ficou vazio depois da normalizacao." }
  return $safe
}

function Format-DcaParameters {
  param($Method)
  return (@($Method.GetParameters() | ForEach-Object { "{0} {1}" -f $_.ParameterType.Name, $_.Name }) -join ", ")
}

# Le uma propriedade que contem uma lista de objetos (ex.: ref_list).
function Get-DcaModelObjectArrayProperty {
  param(
    [Parameter(Mandatory)]$ModelObject,
    [Parameter(Mandatory)][string]$PropertyName
  )

  $baseObject = Get-DcaTeamcenterBaseObject $ModelObject

  $getProperty = $baseObject.GetType().GetMethods() |
    Where-Object { $_.Name -eq "GetProperty" -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType -eq [string] } |
    Select-Object -First 1
  if ($null -eq $getProperty) { return @() }

  $propertyObject = $getProperty.Invoke($baseObject, @([string]$PropertyName))
  if ($null -eq $propertyObject) { return @() }

  $arrayProperty = $propertyObject.GetType().GetProperties() |
    Where-Object { $_.Name -match '(?i)^(ModelObjectArrayValue|ObjectArrayValue)$' } |
    Select-Object -First 1
  if ($null -eq $arrayProperty) { return @() }

  return @($arrayProperty.GetValue($propertyObject, $null) | Where-Object { $null -ne $_ })
}

# Filtra a mensagem de inicializacao do FCC sem ocultar as demais saidas do console.
function Invoke-DcaFilteringFccConsoleOutput {
  param([Parameter(Mandatory)][scriptblock]$Action)

  $originalWriter = [Console]::Out
  $capturedWriter = [System.IO.StringWriter]::new()
  try {
    [Console]::SetOut($capturedWriter)
    & $Action
  }
  finally {
    [Console]::SetOut($originalWriter)
    $reader = [System.IO.StringReader]::new($capturedWriter.ToString())
    try {
      while ($null -ne ($line = $reader.ReadLine())) {
        if ($line -notmatch '^\s*FCC Interface Implementation fms\S+ initialized\.\s*$') {
          $originalWriter.WriteLine($line)
        }
      }
    }
    finally {
      $reader.Dispose()
      $capturedWriter.Dispose()
    }
  }
}

# Cria (uma vez) o FileManagementUtility, que baixa arquivos pelo FMS.
function Get-DcaFmsUtility {
  if ($null -ne $script:DcaFmsUtility) { return $script:DcaFmsUtility }

  $connection = Get-TeamcenterConnection
  $type = Get-DcaLoadedType "Teamcenter.Soa.Client.FileManagementUtility"

  if ($null -eq $type) {
    # Tenta carregar a biblioteca cliente a partir da pasta do Importar GD.
    $importerFolder = [System.IO.Path]::GetDirectoryName(([string]$env:DCA_IMPORTER_PATH).Trim())
    $clientDll = Join-Path -Path $importerFolder -ChildPath "TcSoaClient.dll"

    if (Test-Path -LiteralPath $clientDll -PathType Leaf) {
      try { [void][System.Reflection.Assembly]::LoadFrom($clientDll) } catch { }
    }

    $type = Get-DcaLoadedType "Teamcenter.Soa.Client.FileManagementUtility"
  }

  if ($null -eq $type) {
    throw "Teamcenter.Soa.Client.FileManagementUtility nao foi encontrado. Execute com -Diagnose e envie a saida."
  }

  $constructor = $type.GetConstructors() |
    Where-Object { $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.IsAssignableFrom($connection.GetType()) } |
    Select-Object -First 1

  if ($null -eq $constructor) {
    $signatures = @($type.GetConstructors() | ForEach-Object { "(" + (Format-DcaParameters $_) + ")" }) -join " | "
    throw "Nenhum construtor de FileManagementUtility aceita apenas a conexao. Construtores: $signatures"
  }

  $null = Invoke-DcaFilteringFccConsoleOutput {
    $script:DcaFmsUtility = $constructor.Invoke(@($connection))
  }
  if ($null -eq $script:DcaFmsUtility) { throw "FileManagementUtility retornou NULL." }

  return $script:DcaFmsUtility
}

function Stop-DcaFmsUtility {
  if ($null -eq $script:DcaFmsUtility) { return }

  try {
    $terminate = $script:DcaFmsUtility.GetType().GetMethod("Term")
    if ($null -ne $terminate) { [void]$terminate.Invoke($script:DcaFmsUtility, @()) }
  }
  catch { }

  $script:DcaFmsUtility = $null
}

# Baixa um objeto ImanFile direto para o caminho informado (GetFileToLocation).
function Save-DcaTeamcenterFile {
  param(
    [Parameter(Mandatory)]$ImanFile,
    [Parameter(Mandatory)][string]$DestinationPath
  )

  $fms = Get-DcaFmsUtility
  $fileObject = Get-DcaTeamcenterBaseObject $ImanFile

  # GetFileToLocation(ModelObject file, string destino, callback, contexto)
  $getToLocation = $fms.GetType().GetMethods() |
    Where-Object {
    $_.Name -eq "GetFileToLocation" -and
    $_.GetParameters().Count -eq 4 -and
    $_.GetParameters()[0].ParameterType.IsAssignableFrom($fileObject.GetType())
  } |
    Select-Object -First 1
  if ($null -eq $getToLocation) { throw "FileManagementUtility.GetFileToLocation nao foi encontrado." }

  # Remove arquivo anterior para nao confundir um download antigo com o atual.
  if (Test-Path -LiteralPath $DestinationPath) { Remove-Item -LiteralPath $DestinationPath -Force -ErrorAction Stop }

  $arguments = [object[]]::new(4)
  $arguments[0] = $fileObject
  $arguments[1] = [string]$DestinationPath
  $arguments[2] = $null
  $arguments[3] = $null

  try { $null = $getToLocation.Invoke($fms, $arguments) }
  catch {
    $root = $_.Exception; while ($null -ne $root.InnerException) { $root = $root.InnerException }
    throw "Falha no download pelo FMS: $($root.Message)"
  }

  if (-not (Test-Path -LiteralPath $DestinationPath -PathType Leaf)) {
    throw "O FMS nao gravou o arquivo em '$DestinationPath' (verifique volume, FSC e se a execucao ocorre fora do servidor)."
  }

  $saved = Get-Item -LiteralPath $DestinationPath -ErrorAction Stop
  if ($saved.Length -le 0) { throw "O arquivo salvo esta vazio: '$DestinationPath'." }
}

# Mostra o que o Teamcenter retorna e as assinaturas do FMS (sem baixar nada).
function Show-DcaFmsDiagnostics {
  param($ImanFile)

  Write-Host ""
  Write-Host "  Diagnostico do download (FMS):" -ForegroundColor Cyan

  $type = Get-DcaLoadedType "Teamcenter.Soa.Client.FileManagementUtility"

  if ($null -eq $type) {
    Write-Warn "FileManagementUtility nao esta nos assemblies carregados."
  }
  else {
    Write-Host "    Tipo:     $($type.FullName)" -ForegroundColor Gray
    Write-Host "    Assembly: $($type.Assembly.Location)" -ForegroundColor DarkGray

    foreach ($constructor in $type.GetConstructors()) {
      Write-Host ("    Construtor({0})" -f (Format-DcaParameters $constructor)) -ForegroundColor DarkGray
    }

    foreach ($method in ($type.GetMethods() | Where-Object { $_.Name -match '(?i)(file|term)' -and $_.DeclaringType -eq $type } | Sort-Object Name)) {
      Write-Host ("    {0}({1}) -> {2}" -f $method.Name, (Format-DcaParameters $method), $method.ReturnType.Name) -ForegroundColor DarkGray
    }
  }

  if ($null -ne $ImanFile) {
    $fileObject = Get-DcaTeamcenterBaseObject $ImanFile
    Write-Host "    Tipo tecnico do arquivo: $($fileObject.GetType().FullName)" -ForegroundColor Gray

    try {
      $null = @(Update-DcaModelObjectProperties -ModelObject $fileObject -PropertyNames @("original_file_name", "file_name", "file_ext", "file_size"))
    }
    catch { }

    foreach ($propertyName in @("original_file_name", "file_name", "file_ext", "file_size")) {
      $propertyValue = Get-TeamcenterModelPropertyText -ModelObject $fileObject -PropertyName $propertyName
      Write-Host ("    {0} = '{1}'" -f $propertyName, $propertyValue) -ForegroundColor DarkGray
    }
  }
}

# Quando o codigo retorna mais de um Item, pergunta qual usar.
function Select-DcaItemMatches {
  param(
    [Parameter(Mandatory)][object[]]$ItemMatches,
    [Parameter(Mandatory)][string]$Code
  )

  Write-Host ""
  Write-Host "  Foram encontrados $($ItemMatches.Count) Items com o codigo '$Code':" -ForegroundColor Cyan
  Write-Host ""

  for ($index = 0; $index -lt $ItemMatches.Count; $index++) {
    $candidate = Get-DcaTeamcenterBaseObject $ItemMatches[$index].Item

    $null = @(Update-DcaModelObjectProperties -ModelObject $candidate -PropertyNames @("object_type"))
    $typeText = [string](Get-TeamcenterModelPropertyText -ModelObject $candidate -PropertyName "object_type")

    $revisionText = ""
    try {
      $candidateRevision = Get-TeamcenterRevision -Item $candidate
      if ($null -ne $candidateRevision) {
        $null = @(Update-DcaModelObjectProperties -ModelObject $candidateRevision -PropertyNames @("item_revision_id"))
        $revisionText = [string](Get-TeamcenterModelPropertyText -ModelObject $candidateRevision -PropertyName "item_revision_id")
      }
    }
    catch { }

    Write-Host (
      "  [{0}] {1} | {2} | tipo {3} | revisao {4}" -f
      ($index + 1), $ItemMatches[$index].ItemCode, $ItemMatches[$index].ItemName, $typeText, $revisionText
    ) -ForegroundColor Gray
  }

  Write-Host ""

  while ($true) {
    $answer = ([string](Read-Host "Digite o numero do Item (ou T para todos)")).Trim()

    if ($answer -ieq "T") { return @($ItemMatches) }

    $number = 0
    if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $ItemMatches.Count) {
      return @($ItemMatches[$number - 1])
    }

    Write-Warn "Opcao invalida. Digite um numero entre 1 e $($ItemMatches.Count) ou T."
  }
}

# ============================================================
# LISTA DE CODIGOS
# ============================================================
$rawCodes = @()
if (-not [string]::IsNullOrWhiteSpace($CodesFile)) {
  if (-not (Test-Path -LiteralPath $CodesFile -PathType Leaf)) { Write-Host "Arquivo de codigos nao encontrado: '$CodesFile'." -ForegroundColor Red; exit 1 }
  $rawCodes += @(Get-Content -LiteralPath $CodesFile -Encoding UTF8)
}
if (-not [string]::IsNullOrWhiteSpace($Codes)) { $rawCodes += $Codes }
if ($rawCodes.Count -eq 0) {
  Write-Section -Title "Informar codigos" -NoLeadingBlank
  Write-Host "Digite o codigo do Item que deseja exportar."
  Write-Host "Para varios Items, separe os codigos por virgula."
  Write-Host ""
  $rawCodes += Read-Host "Codigos"
}

$codeList = @(
  ($rawCodes -join ",") -split '[,;\r\n]+' |
    ForEach-Object { ([string]$_).Trim() } |
    Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
    Select-Object -Unique
)

if ($codeList.Count -eq 0) { Write-Host "Nenhum codigo foi informado." -ForegroundColor Red; exit 1 }

# ============================================================
# FLUXO PRINCIPAL
# ============================================================
$results = [System.Collections.Generic.List[object]]::new()

function Add-DcaExportResult {
  param(
    [string]$Code, [string]$ItemType = "", [string]$Revision = "", [string]$Dataset = "",
    [string]$File = "", [Parameter(Mandatory)][string]$Status, [string]$Message = ""
  )

  $results.Add([PSCustomObject]@{
      Code = $Code; ItemType = $ItemType; Revision = $Revision; Dataset = $Dataset
      File = $File; Status = $Status; Message = $Message
  })
}

try {
  Write-Section -Title "Extrair PDFs do Teamcenter" -NoLeadingBlank
  Write-Host ""
  Write-Host "  Codigo(s) informado(s): $($codeList.Count)" -ForegroundColor Gray
  if ($Diagnose) { Write-Warn "Modo diagnostico: nenhum arquivo sera baixado." }
  Write-Host ""

  $null = Invoke-DcaFilteringFccConsoleOutput { Connect-Teamcenter -Quiet }

  if (-not $Diagnose) { $null = New-Item -ItemType Directory -Path $OutputFolder -Force }

  for ($codeIndex = 0; $codeIndex -lt $codeList.Count; $codeIndex++) {
    $code = [string]$codeList[$codeIndex]

    Write-Host ""
    Write-Host ("[{0}/{1}] {2}" -f ($codeIndex + 1), $codeList.Count, $code) -ForegroundColor Cyan

    try {
      $itemMatches = @(Find-DcaTeamcenterItemBySavedQuery -ItemCode $code)

      if ($itemMatches.Count -eq 0) {
        Write-Warn "Item nao encontrado: $code"
        Add-DcaExportResult -Code $code -Status "NAO_ENCONTRADO"
        continue
      }

      if ($itemMatches.Count -gt 1) {
        $itemMatches = @(Select-DcaItemMatches -ItemMatches $itemMatches -Code $code)
      }

      foreach ($itemMatch in $itemMatches) {
        $item = Get-DcaTeamcenterBaseObject $itemMatch.Item

        $null = @(Update-DcaModelObjectProperties -ModelObject $item -PropertyNames @("object_type"))
        $itemTypeName = [string](Get-TeamcenterModelPropertyText -ModelObject $item -PropertyName "object_type")

        $revision = Get-TeamcenterRevision -Item $item
        if ($null -eq $revision) {
          Write-Warn "Item sem revisao: $($itemMatch.ItemCode)"
          Add-DcaExportResult -Code $code -ItemType $itemTypeName -Status "SEM_REVISAO"
          continue
        }

        $null = @(Update-DcaModelObjectProperties -ModelObject $revision -PropertyNames @("item_revision_id"))
        $revisionId = [string](Get-TeamcenterModelPropertyText -ModelObject $revision -PropertyName "item_revision_id")

        if ($Details) { Write-Host "  Item $($itemMatch.ItemCode) | tipo '$itemTypeName' | revisao '$revisionId'" -ForegroundColor DarkGray }

        # Datasets PDF da revisao (sem repetir o mesmo objeto em mais de uma relacao).
        $knownUids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $pdfDatasets = @(
          Show-DcaTeamcenterRevisionDatasets -Revision $revision |
            Where-Object { [string]$_.BusinessType -match '(?i)^PDF$' } |
            Where-Object {
            $uid = Get-DcaModelObjectUid $_.Object
            [string]::IsNullOrWhiteSpace($uid) -or $knownUids.Add($uid)
          }
        )

        if ($pdfDatasets.Count -eq 0) {
          Write-Warn "Sem PDF na revisao $($itemMatch.ItemCode)/$revisionId"
          Add-DcaExportResult -Code $code -ItemType $itemTypeName -Revision $revisionId -Status "SEM_PDF"
          continue
        }

        $fileCounter = 0

        foreach ($dataset in $pdfDatasets) {
          $datasetErrors = @(Update-DcaModelObjectProperties -ModelObject $dataset.Object -PropertyNames @("ref_list"))
          if ($datasetErrors.Count -gt 0 -and $Details) { Write-Warn "ref_list: $($datasetErrors -join ' | ')" }

          $namedReferences = @(Get-DcaModelObjectArrayProperty -ModelObject $dataset.Object -PropertyName "ref_list")

          if ($namedReferences.Count -eq 0) {
            Write-Warn "Dataset '$($dataset.ObjectName)' sem arquivo anexado."
            Add-DcaExportResult -Code $code -ItemType $itemTypeName -Revision $revisionId -Dataset $dataset.ObjectName -Status "SEM_ARQUIVO"
            continue
          }

          foreach ($namedReference in $namedReferences) {
            $fileCounter++

            if ($Diagnose) {
              if (-not $script:DcaFmsDiagnosticShown) {
                Show-DcaFmsDiagnostics -ImanFile $namedReference
                $script:DcaFmsDiagnosticShown = $true
              }

              Write-Info "Dataset PDF localizado: '$($dataset.ObjectName)' (relacao $($dataset.Relation))"
              Add-DcaExportResult -Code $code -ItemType $itemTypeName -Revision $revisionId -Dataset $dataset.ObjectName -Status "DIAGNOSTICO"
              continue
            }

            $nameSuffix = ""
            if ($itemMatches.Count -gt 1) { $nameSuffix += "_" + $itemTypeName }
            if ($fileCounter -gt 1) { $nameSuffix += "_$fileCounter" }

            $fileName = Get-DcaSafeFileName ("{0}_{1}{2}.pdf" -f $itemMatch.ItemCode, $revisionId, $nameSuffix)
            $targetPath = Join-Path -Path $OutputFolder -ChildPath $fileName

            try {
              Save-DcaTeamcenterFile -ImanFile $namedReference -DestinationPath $targetPath
              Write-Success "$($itemMatch.ItemCode)/$revisionId -> $targetPath"
              Add-DcaExportResult -Code $code -ItemType $itemTypeName -Revision $revisionId -Dataset $dataset.ObjectName -File $targetPath -Status "OK"
            }
            catch {
              Write-Failure "$($itemMatch.ItemCode)/${revisionId}: $($_.Exception.Message)"
              Add-DcaExportResult -Code $code -ItemType $itemTypeName -Revision $revisionId -Dataset $dataset.ObjectName -File $targetPath -Status "FALHA" -Message $_.Exception.Message
            }
          }
        }
      }
    }
    catch {
      Write-Failure "${code}: $($_.Exception.Message)"
      Add-DcaExportResult -Code $code -Status "FALHA" -Message $_.Exception.Message
    }
  }
}
catch {
  Write-Failure $_.Exception.Message
  Add-DcaExportResult -Code "" -Status "FALHA" -Message $_.Exception.Message
}
finally {
  Stop-DcaFmsUtility
}

# ============================================================
# RESUMO DA EXTRACAO
# ============================================================
Write-Section -Title "Resumo da extracao"
Write-Host ""

foreach ($group in ($results | Group-Object Status | Sort-Object Name)) {
  $color = switch ($group.Name) {
    "OK" { "Green" }
    "FALHA" { "Red" }
    "NAO_ENCONTRADO" { "Yellow" }
    "SEM_PDF" { "Yellow" }
    default { "Gray" }
  }
  Write-Host ("  {0,-16} {1}" -f $group.Name, $group.Count) -ForegroundColor $color
}

if (-not $Diagnose) {
  Write-Host ""
  Write-Host "  Os PDFs estao na pasta: $OutputFolder" -ForegroundColor Cyan
}

if ($Details) {
  Write-Host ""
  Write-Host ("  Tempo total (busca ate o fim): {0:N2} s" -f $clock.Elapsed.TotalSeconds) -ForegroundColor DarkGray
}

$failureCount = @($results | Where-Object { $_.Status -eq "FALHA" }).Count
if ($failureCount -gt 0) { exit 1 }
exit 0
