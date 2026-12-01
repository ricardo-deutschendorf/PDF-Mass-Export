# ============================================================
# LEITURA DE PROPRIEDADES DO TEAMCENTER
# ============================================================
# Le propriedades textuais dos objetos SOA. Nao altera dados no Teamcenter.
# ============================================================

# Converte um valor simples ou enumeravel em texto.
function ConvertTo-DcaPropertyText {
    param(
        $Value,
        [string]$Separator = ", "
    )

    if ($null -eq $Value) { return "" }

    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        return @(
            $Value |
                ForEach-Object { ([string]$_).Trim() } |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        ) -join $Separator
    }

    return ([string]$Value).Trim()
}

# Le uma propriedade textual de um objeto retornado pela API SOA.
function Get-TeamcenterModelPropertyText {
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        $ModelObject,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$PropertyName
    )

    $ModelObject = Get-DcaTeamcenterBaseObject $ModelObject
    $objectType = $ModelObject.GetType()

    $getPropertyMethod = $objectType.GetMethods() |
        Where-Object {
            $_.Name -match '^(?i:GetProperty|getPropertyObject)$' -and
            $_.GetParameters().Count -eq 1
        } |
        Sort-Object { if ($_.Name -ieq "GetProperty") { 0 } else { 1 } } |
        Select-Object -First 1

    if ($null -eq $getPropertyMethod) {
        if ($Details) {
            Write-Warn "Nenhum metodo GetProperty ou getPropertyObject foi encontrado no tipo '$($objectType.FullName)'."
        }

        return ""
    }

    try {
        $propertyObject = $getPropertyMethod.Invoke(
            $ModelObject,
            @([string]$PropertyName)
        )
        if ($null -eq $propertyObject) { return "" }

        $propertyType = $propertyObject.GetType()

        foreach ($name in @("StringValue", "DisplayableValue", "StringArrayValue")) {
            $property = $propertyType.GetProperty($name)
            if ($null -eq $property) { continue }

            try {
                $text = ConvertTo-DcaPropertyText (
                    $property.GetValue($propertyObject, $null)
                )
            }
            catch {
                continue
            }

            if (-not [string]::IsNullOrWhiteSpace($text)) { return $text }
        }
    }
    catch {
        if ($Details) {
            $rootException = Get-DcaTeamcenterRootException $_.Exception
            Write-Warn "Nao foi possivel ler a propriedade '$PropertyName' do tipo '$($objectType.FullName)': $($rootException.Message)"
        }
    }

    return ""
}

