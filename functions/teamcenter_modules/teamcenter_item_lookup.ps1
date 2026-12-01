# ============================================================
# LOCALIZACAO DE ITEMS NO TEAMCENTER
# ============================================================
# Localiza Items existentes pela Saved Query Item_Name_or_ID e devolve
# os resultados correspondentes ao codigo informado.
# ============================================================

# Remove o wrapper PSObject quando presente.
function Get-DcaTeamcenterBaseObject {
  param($Object)

  if ($null -eq $Object) { return $null }
  if ($null -ne $Object.PSObject.BaseObject) { return $Object.PSObject.BaseObject }
  return $Object
}

# Retorna a excecao interna real.
function Get-DcaTeamcenterRootException {
  param([Parameter(Mandatory)]$Exception)

  while ($null -ne $Exception.InnerException) { $Exception = $Exception.InnerException }
  return $Exception
}

# Localiza um metodo publico pela quantidade de parametros.
function Get-DcaTeamcenterObjectMethod {
  param(
    [Parameter(Mandatory)]$Object,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][int]$ParameterCount
  )

  return $Object.GetType().GetMethods() |
    Where-Object { $_.Name -ieq $Name -and $_.GetParameters().Count -eq $ParameterCount } |
    Select-Object -First 1
}

# Executa Item_Name_or_ID e retorna todos os Items cujo item_id confere.
function Find-DcaTeamcenterItemBySavedQuery {
  param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ItemCode
  )

  $itemCodeClean = $ItemCode.Trim().ToUpperInvariant()
  $connection = Get-TeamcenterConnection

  $queryAssembly = $script:TeamcenterQueryAssemblies |
    Where-Object { [System.IO.Path]::GetFileName([string]$_.Location) -ieq "TcSoaQueryStrong.dll" } |
    Select-Object -First 1
  if ($null -eq $queryAssembly) { throw "TcSoaQueryStrong.dll nao esta carregada." }

  $serviceType = $queryAssembly.GetType(
    "Teamcenter.Services.Strong.Query.SavedQueryService", $false, $false
  )
  if ($null -eq $serviceType) { throw "O tipo SavedQueryService nao foi encontrado." }

  $getService = $serviceType.GetMethods() |
    Where-Object { $_.Name -eq "getService" -and $_.GetParameters().Count -eq 1 } |
    Select-Object -First 1
  if ($null -eq $getService) { throw "SavedQueryService.getService nao foi encontrado." }

  $service = $getService.Invoke($null, @($connection))
  if ($null -eq $service) { throw "SavedQueryService retornou NULL." }

  $getQueries = $serviceType.GetMethods() |
    Where-Object { $_.Name -eq "GetSavedQueries" -and $_.GetParameters().Count -eq 0 } |
    Select-Object -First 1
  if ($null -eq $getQueries) { throw "SavedQueryService.GetSavedQueries nao foi encontrado." }

  $queries = $getQueries.Invoke($service, @())
  if ($null -eq $queries -or $null -eq $queries.Queries) {
    throw "GetSavedQueries nao retornou a lista de consultas."
  }

  $savedQuery = $queries.Queries |
    Where-Object { $_.Name -eq "Item_Name_or_ID" } |
    Select-Object -First 1

  if ($null -eq $savedQuery) {
    throw "A saved query 'Item_Name_or_ID' nao foi encontrada."
  }
  if ($null -eq $savedQuery.Query) {
    throw "A saved query 'Item_Name_or_ID' foi encontrada, mas o objeto Query esta vazio."
  }

  $execute = $serviceType.GetMethods() | Where-Object {
    if ($_.Name -ne "ExecuteSavedQueries" -or $_.GetParameters().Count -ne 1) {
      return $false
    }

    $type = $_.GetParameters()[0].ParameterType
    $type.IsArray -and $type.GetElementType().FullName -eq
    "Teamcenter.Services.Strong.Query._2008_06.SavedQuery.QueryInput"
  } | Select-Object -First 1

  if ($null -eq $execute) {
    throw "ExecuteSavedQueries da versao 2008_06 nao foi encontrado."
  }

  $inputType = $execute.GetParameters()[0].ParameterType.GetElementType()
  if ($null -eq $inputType) {
    throw "O tipo QueryInput aceito por ExecuteSavedQueries nao foi identificado."
  }

  $input = [System.Activator]::CreateInstance($inputType)
  if ($null -eq $input) { throw "Nao foi possivel criar QueryInput." }

  $input.Query = $savedQuery.Query
  $input.Entries = [string[]]@("Item ID")
  $input.Values = [string[]]@($itemCodeClean)
  $input.MaxNumToReturn = 50
  $input.LimitList = $null
  $input.ClientId = "DcaExistingItemLookup"
  $input.RequestId = "DcaExistingItemLookup_$([guid]::NewGuid().ToString('N'))"

  $inputArray = [System.Array]::CreateInstance($inputType, 1)
  $inputArray.SetValue($input, 0)

  if ($Details) {
    Write-Host "  Executando saved query Item_Name_or_ID:" -ForegroundColor Cyan
    Write-Host "    Campo: Item ID" -ForegroundColor DarkGray
    Write-Host "    Valor: '$itemCodeClean'" -ForegroundColor DarkGray
  }

  try {
    $response = $execute.Invoke($service, [object[]]@(,$inputArray))
  }
  catch {
    $rootError = Get-DcaTeamcenterRootException $_.Exception
    throw "Falha ao executar Item_Name_or_ID para '$itemCodeClean': $($rootError.Message)"
  }

  $objectUids = @(
    if ($null -ne $response -and $null -ne $response.ArrayOfResults) {
      $response.ArrayOfResults.ObjectUIDS |
        ForEach-Object { ([string]$_).Trim() } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Sort-Object -Unique
    }
  )

  if ($Details) {
    Write-Host "  UIDs retornados pela saved query: $($objectUids.Count)" -ForegroundColor DarkGray
  }
  if ($objectUids.Count -eq 0) { return @() }

  $dataService = Get-TeamcenterDataManagementService
  $getProperties = Get-DcaTeamcenterObjectMethod -Object $dataService -Name "GetProperties" -ParameterCount 2
  $loadObjects = Get-DcaTeamcenterObjectMethod -Object $dataService -Name "LoadObjects" -ParameterCount 1

  if ($null -eq $getProperties) {
    throw "DataManagementService.GetProperties nao foi encontrado."
  }
  if ($null -eq $loadObjects) {
    throw "DataManagementService.LoadObjects nao foi encontrado."
  }

  $modelArrayType = $getProperties.GetParameters()[0].ParameterType
  if (-not $modelArrayType.IsArray) {
    throw "O primeiro parametro de GetProperties nao e um array."
  }

  $modelType = $modelArrayType.GetElementType()
  if ($null -eq $modelType) {
    throw "O tipo de objeto de GetProperties nao foi identificado."
  }

  $matches = [System.Collections.Generic.List[object]]::new()
  $plainObjectMethod = $null

  foreach ($objectUid in $objectUids) {
    $serviceData = $loadObjects.Invoke(
      $dataService,
      [object[]]@(,[string[]]@([string]$objectUid))
    )
    if ($null -eq $serviceData) { continue }

    if ($null -eq $plainObjectMethod) {
      $plainObjectMethod = Get-DcaTeamcenterObjectMethod `
        -Object $serviceData -Name "GetPlainObject" -ParameterCount 1

      if ($null -eq $plainObjectMethod) {
        throw "ServiceData.GetPlainObject nao foi encontrado."
      }
    }

    $item = Get-DcaTeamcenterBaseObject (
      $plainObjectMethod.Invoke($serviceData, @([int]0))
    )
    if ($null -eq $item) { continue }

    try {
      $objects = [System.Array]::CreateInstance($modelType, 1)
      $objects.SetValue($item, 0)
      $null = $getProperties.Invoke(
        $dataService,
        [object[]]@($objects, [string[]]@("item_id", "object_name"))
      )
    }
    catch {
      if ($Details) {
        $rootException = Get-DcaTeamcenterRootException $_.Exception
        Write-Warn "Nao foi possivel carregar as propriedades do objeto '$objectUid': $($rootException.Message)"
      }
    }

    $foundCode = Get-TeamcenterModelPropertyText -ModelObject $item -PropertyName "item_id"
    $foundName = Get-TeamcenterModelPropertyText -ModelObject $item -PropertyName "object_name"

    if ($Details) {
      Write-Host "  Objeto retornado pela saved query:" -ForegroundColor DarkGray
      Write-Host "    UID:  $objectUid" -ForegroundColor DarkGray
      Write-Host "    Tipo: $($item.GetType().FullName)" -ForegroundColor DarkGray
      Write-Host "    Nome: '$foundName'" -ForegroundColor DarkGray
    }

    if ($foundCode -ieq $itemCodeClean) {
      $matches.Add([PSCustomObject]@{
          ItemCode = [string]$foundCode
          ItemName = [string]$foundName
          ItemType = $item.GetType().Name
          ObjectUid = [string]$objectUid
          Item = $item
        })
    }
    elseif ($Details) {
      Write-Warn "O objeto foi descartado porque o item_id '$foundCode' difere de '$itemCodeClean'."
    }
  }

  return $matches.ToArray()
}
