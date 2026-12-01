# ============================================================
# REVISOES E DATASETS DO TEAMCENTER
# ============================================================
# Recupera a revisao de um Item e consulta os Datasets relacionados.
# Este fluxo e somente de leitura.
# ============================================================

# Localiza a revisao do Item com getItemRevisionfromItem (Importar GD).
function Get-TeamcenterRevision {
  param([Parameter(Mandatory)][ValidateNotNull()]$Item)

  if ($null -eq $Item) { throw "O Item do Teamcenter nao foi fornecido." }
  if ($null -eq $script:TeamcenterFunctions) { throw "As funcoes do Teamcenter nao foram carregadas. Execute Connect-Teamcenter primeiro." }

  # PSObject.BaseObject recupera o objeto tecnico quando o PowerShell o encapsula.
  if ($null -ne $Item.PSObject.BaseObject) { $Item = $Item.PSObject.BaseObject }

  $getRevisionMethod = Get-TeamcenterMethod -MethodName "getItemRevisionfromItem" -ParameterCount 1

  try { $revision = $getRevisionMethod.Invoke($null, @($Item)) }
  catch {
    $root = $_.Exception; while ($null -ne $root.InnerException) { $root = $root.InnerException }
    throw "Nao foi possivel recuperar a revisao do Item: $($root.Message)"
  }

  if ($null -eq $revision) { return $null }
  if ($null -ne $revision.PSObject.BaseObject) { $revision = $revision.PSObject.BaseObject }

  return $revision
}

# Diagnostico: le as relacoes mais comuns da revisao e retorna os objetos
# secundarios encontrados. So le; nenhum Dataset e criado, alterado ou removido.
function Show-DcaTeamcenterRevisionDatasets {
  param(
    [Parameter(Mandatory)][ValidateNotNull()]$Revision,
    [string[]]$RelationNames
  )

  # --- 1. Normalizar e validar a revisao ---
  if ($null -ne $Revision.PSObject.BaseObject) { $Revision = $Revision.PSObject.BaseObject }
  if ($null -eq $Revision) { throw "A revisao nao foi fornecida para o diagnostico dos Datasets." }

  $revisionTypeName = $Revision.GetType().FullName
  if ($revisionTypeName -notmatch '(?i)(ItemRevision|Revision)$') {
    throw "O objeto recebido nao e uma revisao valida. Tipo recebido: '$revisionTypeName'."
  }

  # --- 2. Obter o DataManagementService e o metodo GetProperties ---
  $dataManagementService = Get-TeamcenterDataManagementService

  $getPropertiesMethod = $dataManagementService.GetType().GetMethods() |
    Where-Object { $_.Name -ieq "GetProperties" -and $_.GetParameters().Count -eq 2 } | Select-Object -First 1
  if ($null -eq $getPropertiesMethod) { throw "DataManagementService.GetProperties nao foi encontrado." }

  # A relacao usada pelo Importar GD varia conforme o modelo do Teamcenter:
  # testa as mais comuns sem assumir qual e a usada.
  $relationPropertyNames = [string[]]@("IMAN_specification", "IMAN_reference", "IMAN_Rendering", "IMAN_manifestation", "IMAN_requirement")
  if ($null -ne $RelationNames -and $RelationNames.Count -gt 0) { $relationPropertyNames = [string[]]$RelationNames }

  # --- 3. Carregar as propriedades da revisao ---
  $revisionArrayType = $getPropertiesMethod.GetParameters()[0].ParameterType
  if (-not $revisionArrayType.IsArray) { throw "O primeiro parametro de GetProperties nao e um array." }

  $modelObjectType = $revisionArrayType.GetElementType()
  if ($null -eq $modelObjectType) { throw "O tipo dos objetos de GetProperties nao foi identificado." }

  $loadProperties = {
    param($objectArray, $names)
    $arguments = [object[]]::new(2); $arguments[0] = $objectArray; $arguments[1] = $names
    $getPropertiesMethod.Invoke($dataManagementService, $arguments)
  }

  $revisionArray = [System.Array]::CreateInstance($modelObjectType, 1)
  $revisionArray.SetValue($Revision, 0)

  $propertyResponse = & $loadProperties $revisionArray $relationPropertyNames
  if ($null -ne $propertyResponse) {
    $propertyErrors = @(Get-TeamcenterServiceErrors -ServiceData $propertyResponse)
    if ($propertyErrors.Count -gt 0) { Write-Warn "Algumas propriedades nao puderam ser carregadas: $($propertyErrors -join ' | ')" }
  }

  # --- 4. GetProperty (a versao atual do modelo cliente nao tem GetPropertyObject) ---
  $getPropertyMethod = $Revision.GetType().GetMethods() |
    Where-Object { $_.Name -eq "GetProperty" -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType -eq [string] } |
    Select-Object -First 1
  if ($null -eq $getPropertyMethod) { throw "O metodo GetProperty(string) nao foi encontrado no objeto de revisao '$revisionTypeName'." }

  # --- 5. Ler os objetos de cada relacao ---
  if ($Details) {
    Write-AnimatedLine ""
    Write-Host "  Diagnostico das relacoes da revisao:" -ForegroundColor Cyan
    Write-Host "  Tipo da revisao: $revisionTypeName" -ForegroundColor DarkGray
    Write-Host ""
  }

  $foundObjects = [System.Collections.Generic.List[object]]::new()

  foreach ($relationName in $relationPropertyNames) {
    if ($Details) { Write-Host "  Relacao: $relationName" -ForegroundColor White }

    try {
      $propertyObject = $getPropertyMethod.Invoke($Revision, @([string]$relationName))

      if ($null -eq $propertyObject) {
        if ($Details) { Write-Host "    Propriedade nao disponivel." -ForegroundColor DarkGray }
        continue
      }

      # A colecao pode vir de uma propriedade publica ou de um getter, conforme a versao das bibliotecas SOA.
      $arrayValueProperty = $propertyObject.GetType().GetProperties() |
        Where-Object { $_.Name -match "(?i)^(ModelObjectArrayValue|ObjectArrayValue)$" } | Select-Object -First 1

      $relatedObjects = @()

      if ($null -ne $arrayValueProperty) { $relatedObjects = @($arrayValueProperty.GetValue($propertyObject, $null)) }
      else {
        $arrayValueMethod = $propertyObject.GetType().GetMethods() |
          Where-Object { $_.Name -match "(?i)^(get_|Get)(ModelObjectArrayValue|ObjectArrayValue)$" -and $_.GetParameters().Count -eq 0 } |
          Select-Object -First 1

        if ($null -ne $arrayValueMethod) { $relatedObjects = @($arrayValueMethod.Invoke($propertyObject, @())) }
        elseif ($Details) {
          Write-Host "    O tipo da propriedade nao disponibiliza um array de objetos relacionados." -ForegroundColor DarkGray
          Write-Host "    Tipo da propriedade: $($propertyObject.GetType().FullName)" -ForegroundColor DarkGray
        }
      }

      $relatedObjects = @($relatedObjects | Where-Object { $null -ne $_ })

      if ($relatedObjects.Count -eq 0) {
        if ($Details) { Write-Host "    Nenhum objeto relacionado." -ForegroundColor DarkGray }
        continue
      }
      if ($Details) { Write-Host "    Objetos encontrados: $($relatedObjects.Count)" -ForegroundColor Green }

      # Carrega as propriedades que identificam os objetos relacionados e comparam os Datasets.
      try {
        $relatedObjectArray = [System.Array]::CreateInstance($modelObjectType, $relatedObjects.Count)
        for ($i = 0; $i -lt $relatedObjects.Count; $i++) {
          if ($null -ne $relatedObjects[$i].PSObject.BaseObject) { $relatedObjects[$i] = $relatedObjects[$i].PSObject.BaseObject }
          $relatedObjectArray.SetValue($relatedObjects[$i], $i)
        }

        $relatedPropertyResponse = & $loadProperties $relatedObjectArray ([string[]]@("object_name", "object_string", "object_type"))

        if ($null -ne $relatedPropertyResponse) {
          $relatedPropertyErrors = @(Get-TeamcenterServiceErrors -ServiceData $relatedPropertyResponse)
          if ($relatedPropertyErrors.Count -gt 0 -and $Details) {
            Write-Warn "Algumas propriedades dos objetos relacionados nao foram carregadas: $($relatedPropertyErrors -join ' | ')"
          }
        }
      }
      catch {
        if ($Details) {
          $root = $_.Exception; while ($null -ne $root.InnerException) { $root = $root.InnerException }
          Write-Warn "Nao foi possivel carregar todas as propriedades dos objetos relacionados: $($root.Message)"
        }
      }

      foreach ($related in $relatedObjects) {
        if ($null -ne $related.PSObject.BaseObject) { $related = $related.PSObject.BaseObject }

        $relatedTypeName = $related.GetType().FullName
        $relatedName = Get-TeamcenterModelPropertyText -ModelObject $related -PropertyName "object_name"
        $relatedId = Get-TeamcenterModelPropertyText -ModelObject $related -PropertyName "object_string"
        $relatedBusinessType = Get-TeamcenterModelPropertyText -ModelObject $related -PropertyName "object_type"

        if ($Details) {
          Write-Host "    Tipo tecnico: $relatedTypeName" -ForegroundColor Gray
          if (-not [string]::IsNullOrWhiteSpace([string]$relatedBusinessType)) { Write-Host "    Tipo Teamcenter: '$relatedBusinessType'" -ForegroundColor Gray }
          Write-Host "    Nome: '$relatedName'" -ForegroundColor Gray
          if (-not [string]::IsNullOrWhiteSpace([string]$relatedId)) { Write-Host "    Identificacao: '$relatedId'" -ForegroundColor DarkGray }
          Write-Host ""
        }

        $foundObjects.Add([PSCustomObject]@{
            Relation = $relationName
            TypeName = $relatedTypeName
            BusinessType = [string]$relatedBusinessType
            ObjectName = [string]$relatedName
            ObjectString = [string]$relatedId
            Object = $related
        })
      }
    }
    catch {
      $root = $_.Exception; while ($null -ne $root.InnerException) { $root = $root.InnerException }
      if ($Details) { Write-Host "    Nao foi possivel ler: $($root.Message)" -ForegroundColor DarkGray }
    }
  }

  return $foundObjects.ToArray()
}

# ============================================================
# PROPRIEDADES DOS OBJETOS
# ============================================================

function Get-DcaModelObjectUid {
  param($ModelObject)

  if ($null -eq $ModelObject) { return "" }

  try { return ([string]$ModelObject.Uid).Trim() }
  catch { return "" }
}

# Carrega propriedades de um objeto e devolve os erros do servico.
function Update-DcaModelObjectProperties {
  param(
    [Parameter(Mandatory)]$ModelObject,
    [Parameter(Mandatory)][string[]]$PropertyNames
  )

  if ($null -ne $ModelObject.PSObject.BaseObject) { $ModelObject = $ModelObject.PSObject.BaseObject }

  $dataManagementService = Get-TeamcenterDataManagementService

  $getPropertiesMethod = $dataManagementService.GetType().GetMethods() |
    Where-Object { $_.Name -ieq "GetProperties" -and $_.GetParameters().Count -eq 2 } | Select-Object -First 1
  if ($null -eq $getPropertiesMethod) { throw "DataManagementService.GetProperties nao foi encontrado." }

  $objectType = $getPropertiesMethod.GetParameters()[0].ParameterType.GetElementType()
  $objectArray = [System.Array]::CreateInstance($objectType, 1)
  $objectArray.SetValue($ModelObject, 0)

  $arguments = [object[]]::new(2)
  $arguments[0] = $objectArray
  $arguments[1] = [string[]]$PropertyNames

  $response = $getPropertiesMethod.Invoke($dataManagementService, $arguments)
  if ($null -eq $response) { return @() }

  return @(Get-TeamcenterServiceErrors -ServiceData $response)
}

