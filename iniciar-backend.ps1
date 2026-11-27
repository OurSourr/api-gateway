$ErrorActionPreference = "Stop"

# ============================================================
# OUR SOUR - AUTOMATIZADOR DE ARRANQUE DEL BACKEND
# Windows PowerShell - Java 21 - MySQL 8.4
# ============================================================

$raiz = Split-Path -Parent $PSScriptRoot

$servicios = @(
    @{ Nombre = "ms-catalogo"; Puerto = 8081 },
    @{ Nombre = "ms-identidad"; Puerto = 8083 },
    @{ Nombre = "ms-pedidos"; Puerto = 8082 },
    @{ Nombre = "ms-recetas"; Puerto = 8084 },
    @{ Nombre = "api-gateway"; Puerto = 8080 }
)

function Escribir-Paso {
    param([string]$Mensaje)

    Write-Host ""
    Write-Host ">>> $Mensaje" -ForegroundColor Cyan
}

function Puerto-Ocupado {
    param([int]$Puerto)

    return [bool](Get-NetTCPConnection `
        -LocalPort $Puerto `
        -State Listen `
        -ErrorAction SilentlyContinue)
}

function Iniciar-Servicio {
    param(
        [string]$Nombre,
        [int]$Puerto
    )

    Escribir-Paso "Iniciando $Nombre en puerto $Puerto"

    $ruta = Join-Path $raiz $Nombre

    $proceso = Start-Process `
        -FilePath "cmd.exe" `
        -ArgumentList "/c", "mvnw.cmd spring-boot:run" `
        -WorkingDirectory $ruta `
        -PassThru

    $limite = (Get-Date).AddMinutes(5)

    while ((Get-Date) -lt $limite) {

        if ($proceso.HasExited) {
            throw "$Nombre termino antes de iniciar correctamente."
        }

        if (Puerto-Ocupado $Puerto) {
            Write-Host "$Nombre escucha en puerto $Puerto." `
                -ForegroundColor Green
            return
        }

        Start-Sleep -Seconds 2
    }

    throw "Tiempo de espera agotado para $Nombre."
}

function Ejecutar-SQL {
    param([string]$Contenido)

    $Contenido | & $mysql `
        --host=127.0.0.1 `
        --port=3306 `
        --user=root `
        --default-character-set=utf8mb4 `
        --batch `
        --skip-column-names

    if ($LASTEXITCODE -ne 0) {
        throw "Error durante la ejecucion de MySQL."
    }
}

$javaAnterior = $env:JAVA_HOME
$pathAnterior = $env:Path
$dbAnterior = $env:DB_PASSWORD
$jwtAnterior = $env:JWT_SECRET
$mysqlAnterior = $env:MYSQL_PWD
$jsonAnterior = $env:SPRING_APPLICATION_JSON
$encodingAnterior = $OutputEncoding

try {

    Clear-Host

    Write-Host "========================================"
    Write-Host " OUR SOUR - INICIO DEL BACKEND"
    Write-Host "========================================"

    # --------------------------------------------------------
    # 1. Verificar repositorios y puertos
    # --------------------------------------------------------

    Escribir-Paso "Verificando repositorios y puertos"

    foreach ($servicio in $servicios) {

        $ruta = Join-Path $raiz $servicio.Nombre
        $wrapper = Join-Path $ruta "mvnw.cmd"

        if (-not (Test-Path $wrapper)) {
            throw "No se encontro Maven Wrapper en $ruta"
        }

        if (Puerto-Ocupado $servicio.Puerto) {
            throw "Puerto $($servicio.Puerto) ocupado. Detenga el servicio anterior."
        }
    }

    $schema = Join-Path $raiz "ms-recetas\database\schema.sql"
    $seed = Join-Path $raiz "ms-recetas\database\seed.sql"

    if (-not (Test-Path $schema)) {
        throw "No se encontro schema.sql"
    }

    if (-not (Test-Path $seed)) {
        throw "No se encontro seed.sql"
    }

    # --------------------------------------------------------
    # 2. Localizar Java 21
    # --------------------------------------------------------

    Escribir-Paso "Buscando Java 21"

    $candidatos = @()

    if ($env:JAVA_HOME) {
        $candidatos += $env:JAVA_HOME
    }

    $comandoJava = Get-Command java.exe -ErrorAction SilentlyContinue

    if ($comandoJava) {
        $candidatos += Split-Path -Parent (
            Split-Path -Parent $comandoJava.Source
        )
    }

    $directoriosJava = @(
        "$env:ProgramFiles\Java",
        "$env:ProgramFiles\Eclipse Adoptium",
        "$env:ProgramFiles\Microsoft"
    )

    foreach ($directorio in $directoriosJava) {
        if (Test-Path $directorio) {
            $candidatos += Get-ChildItem $directorio `
                -Directory |
                Select-Object -ExpandProperty FullName
        }
    }

    $jdk = $null

    foreach ($candidato in $candidatos) {

        $archivoRelease = Join-Path $candidato "release"
        $javaExe = Join-Path $candidato "bin\java.exe"
        $javacExe = Join-Path $candidato "bin\javac.exe"

        if ((Test-Path $archivoRelease) -and
            (Test-Path $javaExe) -and
            (Test-Path $javacExe)) {

            $version = Get-Content $archivoRelease

            if ($version -match '^JAVA_VERSION="21(\.|")') {
                $jdk = $candidato
                break
            }
        }
    }

    if (-not $jdk) {
        throw "No se encontro un JDK 21. Configure JAVA_HOME."
    }

    $env:JAVA_HOME = $jdk
    $env:Path = "$jdk\bin;$env:Path"

    Write-Host "JDK seleccionado: $jdk" -ForegroundColor Green

    # --------------------------------------------------------
    # 3. Localizar MySQL
    # --------------------------------------------------------

    Escribir-Paso "Buscando cliente MySQL"

    $comandoMysql = Get-Command mysql.exe `
        -ErrorAction SilentlyContinue

    if ($comandoMysql) {
        $mysql = $comandoMysql.Source
    }
    else {
        $mysql = "$env:ProgramFiles\MySQL\MySQL Server 8.4\bin\mysql.exe"
    }

    if (-not (Test-Path $mysql)) {
        throw "No se encontro mysql.exe. Agregue MySQL al PATH."
    }

    if (-not (Puerto-Ocupado 3306)) {
        throw "MySQL no esta escuchando en el puerto 3306."
    }

    # --------------------------------------------------------
    # 4. Configurar credenciales locales
    # --------------------------------------------------------

    Escribir-Paso "Configurando conexion a MySQL"

    $passwordSeguro = Read-Host `
        "Ingrese la contrasena local de MySQL root" `
        -AsSecureString

    $puntero = [Runtime.InteropServices.Marshal]::SecureStringToBSTR(
        $passwordSeguro
    )

    try {
        $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
            $puntero
        )
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($puntero)
    }

    $env:DB_PASSWORD = $password
    $env:MYSQL_PWD = $password

    # Permite tambien instalaciones con contrasena vacia.
    $env:SPRING_APPLICATION_JSON = @{
        spring = @{
            datasource = @{
                password = $password
            }
        }
    } | ConvertTo-Json -Compress

    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)

    Ejecutar-SQL "SELECT 'Conexion MySQL correcta';"

    # --------------------------------------------------------
    # 5. Generar clave JWT compartida
    # --------------------------------------------------------

    Escribir-Paso "Generando clave JWT"

    $bytes = New-Object byte[] 32
    $generador = [Security.Cryptography.RandomNumberGenerator]::Create()

    try {
        $generador.GetBytes($bytes)
        $env:JWT_SECRET = [Convert]::ToBase64String($bytes)
    }
    finally {
        $generador.Dispose()
    }

    # --------------------------------------------------------
    # 6. Preparar esquema de Recetas
    # --------------------------------------------------------

    Escribir-Paso "Verificando base de datos de Recetas"

    $tablas = @(Ejecutar-SQL @"
SELECT TABLE_NAME
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = 'our_sour_recetas'
AND TABLE_TYPE = 'BASE TABLE';
"@)

    $esperadas = @(
        "categoria_ingrediente",
        "ingrediente",
        "receta",
        "receta_ingrediente",
        "paso_receta",
        "receta_producto"
    )

    if ($tablas.Count -eq 0) {

        Escribir-Paso "Creando esquema de Recetas"

        Ejecutar-SQL (
            Get-Content $schema -Raw -Encoding UTF8
        )
    }
    else {

        foreach ($tabla in $esperadas) {
            if ($tabla -notin $tablas) {
                throw "Esquema incompleto. Falta la tabla $tabla."
            }
        }

        Write-Host "Esquema existente conservado." `
            -ForegroundColor Green
    }

    # --------------------------------------------------------
    # 7. Iniciar Catalogo
    # --------------------------------------------------------

    Iniciar-Servicio "ms-catalogo" 8081

    # Esperar a que los productos iniciales esten disponibles.
    $producto = $null
    $limite = (Get-Date).AddMinutes(2)

    while ((Get-Date) -lt $limite) {

        try {
            $productos = Invoke-RestMethod `
                -Uri "http://localhost:8081/api/v1/productos" `
                -TimeoutSec 5

            $producto = $productos |
                Where-Object {
                    $_.nombre -eq "Sour Tradicional 1L" -and
                    $_.activo
                } |
                Select-Object -First 1

            if ($producto) {
                break
            }
        }
        catch {
            # Catalogo puede estar terminando su inicializacion.
        }

        Start-Sleep -Seconds 2
    }

    if (-not $producto) {
        throw "No se encontro el producto activo Sour Tradicional 1L."
    }

    # --------------------------------------------------------
    # 8. Cargar datos iniciales de Recetas
    # --------------------------------------------------------

    Escribir-Paso "Preparando datos iniciales de Recetas"

    $idProducto = [int]$producto.idProducto

    if ($idProducto -le 0) {
        throw "Identificador de producto invalido."
    }

    $contenidoSeed = Get-Content $seed -Raw -Encoding UTF8

    $sql = "SET @id_producto_tradicional = $idProducto;`n"
    $sql += $contenidoSeed

    Ejecutar-SQL $sql

    # --------------------------------------------------------
    # 9. Iniciar servicios restantes
    # --------------------------------------------------------

    Iniciar-Servicio "ms-identidad" 8083
    Iniciar-Servicio "ms-pedidos" 8082
    Iniciar-Servicio "ms-recetas" 8084
    Iniciar-Servicio "api-gateway" 8080

    # --------------------------------------------------------
    # 10. Resultado
    # --------------------------------------------------------

    Write-Host ""
    Write-Host "========================================"
    Write-Host " BACKEND OUR SOUR INICIADO" -ForegroundColor Green
    Write-Host "========================================"

    foreach ($servicio in $servicios) {
        Write-Host "$($servicio.Nombre): http://localhost:$($servicio.Puerto)"
    }

    Write-Host ""
    Write-Host "Gateway Android Emulator: http://10.0.2.2:8080/"
    Write-Host "Mantenga abiertas las ventanas de los servicios."
    Write-Host "La integracion HTTP debe verificarse despues del arranque."
}
catch {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Si se iniciaron servicios, revise sus ventanas."
    throw
}
finally {
    $env:JAVA_HOME = $javaAnterior
    $env:Path = $pathAnterior
    $env:DB_PASSWORD = $dbAnterior
    $env:JWT_SECRET = $jwtAnterior
    $env:MYSQL_PWD = $mysqlAnterior
    $env:SPRING_APPLICATION_JSON = $jsonAnterior
    $OutputEncoding = $encodingAnterior
}