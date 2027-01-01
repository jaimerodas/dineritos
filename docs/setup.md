# Instalar, correr y desplegar

## Requisitos

- Ruby 4.0, en la versión exacta de `.ruby-version`.
- git. La app lo usa para el ledger.
- Una llave de OpenAI o de Anthropic, para clasificar y extraer.
- rustledger, para los reportes y la revisión de errores.

En la laptop, instala rustledger con `brew install rustledger`. La app busca
`rledger` en el PATH, o en la variable `RLEDGER`. Sin rustledger, los reportes
muestran el error y lo demás funciona.

## Correr en la laptop

1. Instala las gemas con `bundle install`.
2. Corre `bin/dev`.
3. Abre http://localhost:3000.
4. Escribe `admin@localhost` y presiona "Mandar enlace".
5. Abre el enlace que sale en la terminal de `bin/dev` y presiona "Entrar".
6. Presiona "Dar de alta una cuenta" y llena la forma.

`bin/dev` no necesita `.env`. La primera vez, crea un ledger en
`~/.local/share/dineritos/ledger` con `bin/new-ledger`. Ese ledger no tiene
remoto, así que cada commit se queda en él. Los PDF quedan en
`~/.local/share/dineritos/pdfs`.

### Extraer estados de cuenta

1. Copia `.env.example` a `.env`.
2. Pon tu llave de OpenAI en `OPENAI_API_KEY`.
3. Corre `bin/dev` otra vez.

Si prefieres Claude, pon `LLM_PROVIDER=anthropic` y `ANTHROPIC_API_KEY` en
lugar de `OPENAI_API_KEY`. El nombre del modelo va en cada `spec.json` de
`prompts/` (ver [ledger.md](ledger.md#los-prompts)).

Cada PDF que subes cuesta una llamada al modelo para clasificarlo, salvo uno
que se llame `Clave YYMM.pdf`. La extracción cuesta otra llamada y hace commit
en el ledger, con Procesar o sola (ver [Sin confirmar](#sin-confirmar)). Sin llave, la app no clasifica ni extrae: en Subidas solo guarda
el PDF, con la cuenta y el periodo que elijas.

### Si ya tienes un ledger

Un ledger de Beancount que ya existe sirve tal cual. Dineritos le agrega
`config/` y no toca lo demás.

1. Corre `bin/new-ledger <ruta de tu ledger>`.
2. Pon la ruta en `LEDGER_REPO` de `.env`.
3. Si tu archivo principal no se llama `main.beancount`, pon su nombre en
   `LEDGER_MAIN_FILE` de `.env`.
4. Corre `bin/dev`.
5. En Cuentas, da de alta cada cuenta que recibe estados de cuenta.

`bin/new-ledger` agrega lo que falta: `config/accounts.yaml`, `config/rules/`
y `accounts/`. No cambia los archivos que ya existen. Si el directorio no es
un repo de git, hace `git init`. Al final hace un commit con lo que agregó.

`bin/dev` enlaza tu ledger en `tmp/dev/ledger`. El primer arranque crea la
base de datos en `tmp/dev`, la registra como tu ledger y mueve el enlace a
`tmp/dev/ledgers/<id>/repo`. Tu ledger no se mueve. El log de corridas, los
PDF y las subidas quedan en `tmp/dev`, no junto a tu ledger. Si no encuentra
el archivo principal en ese primer arranque, la app se detiene y lista los
archivos `.beancount` que ve.

En la forma de cuenta nueva, el campo de la cuenta Beancount ofrece las
cuentas de activo y pasivo que tu ledger ya abre.

### Un ledger de demostración

`bin/demo-ledger <dir>` crea un ledger inventado para enseñar la app sin
enseñar tus finanzas. Tiene tres cuentas en bancos con nombres de dioses
griegos y dos años de estados de cuenta. También trae reglas, aserciones de
saldo, PDF de relleno y una bitácora.

Las opciones `--persona employee|contractor`, `--income`, `--months` y
`--seed` cambian la historia. El script imprime la semilla al terminar. La
misma semilla da el mismo ledger. Para verlo, corre
`LEDGER_DIR=<dir>/ledger bin/dev`.

### Los PDF en un bucket

Para guardar los PDF en un bucket, llena las cuatro variables `S3_*` de
`.env`. Sirve cualquier almacenamiento compatible con S3: Backblaze B2, AWS,
Cloudflare R2, Hetzner, DigitalOcean Spaces o MinIO. Si llenas solo algunas,
la página de la cuenta dice cuáles faltan.

## Variables de entorno

| Variable | Uso |
|---|---|
| `DATA_DIR` | El volumen: la base de datos y `ledgers/<id>/`, con el clon, el log de corridas, las subidas y los PDF de cada ledger. Obligatoria. `bin/dev` la pone por ti. |
| `ADMIN_EMAIL` | El correo del primer admin. La app lo crea en el primer arranque. `bin/dev` usa `admin@localhost`. |
| `LEDGER_DIR`, `LEDGER_MAIN_FILE` | Solo para el primer arranque: el clon que la app adopta (por defecto `DATA_DIR/ledger`) y su archivo principal (por defecto `main.beancount`). La app guarda los dos en la base de datos. |
| `SESSION_SECRET` | Firma la cookie de sesión, que dura 30 días. Obligatoria, de 64 bytes o más: `openssl rand -hex 64`. Si la cambias, todos los dispositivos cierran sesión. `bin/dev` pone una fija. |
| `APP_URL` | La dirección de la app, para los enlaces de los correos de entrada y para las llaves de acceso. Obligatoria. Si cambia el dominio, las llaves de acceso dejan de servir y hay que entrar por correo. `bin/dev` usa `http://localhost:3000`. |
| `POSTMARK_API_TOKEN`, `MAIL_FROM` | El token de Postmark y el remitente de los correos de entrada. Sin el token, el enlace sale en el log. |
| `BANXICO_TOKEN` | El [token del Banco de México](https://www.banxico.org.mx/SieAPIRest/service/v1/token), para el tipo de cambio del dólar de cada mes (ver [El tipo de cambio](ledger.md#el-tipo-de-cambio)). Sin él, los precios del dólar se escriben a mano. |
| `LLM_PROVIDER` | El proveedor del modelo: `openai` (por defecto) o `anthropic`. |
| `OPENAI_API_KEY`, `ANTHROPIC_API_KEY` | La llave del proveedor. Sin ella, la app no clasifica ni extrae: solo guarda los PDF. |
| `LLM_TIMEOUT` | Los segundos que la app espera al modelo en una extracción. Por defecto, 900. |
| `S3_ENDPOINT`, `S3_BUCKET`, `S3_KEY_ID`, `S3_KEY` | Un bucket compatible con S3 para los PDF. El endpoint es el host, sin `https://`. Sin las cuatro, los PDF quedan en `pdfs/` de cada ledger. |
| `S3_REGION` | La región para la firma. Por defecto, el segundo segmento del endpoint, que es lo que esperan B2 y AWS (`s3.us-west-000.backblazeb2.com`). R2 usa `auto`, Hetzner su ubicación (`fsn1`), DigitalOcean y MinIO `us-east-1`. |
| `S3_PATH_STYLE` | Con `1`, el bucket va en la ruta (`endpoint/bucket/llave`) y no en el host (`bucket.endpoint/llave`). Sirve para MinIO en localhost o para un bucket con punto en el nombre. |
| `PUMA_THREADS` | El número de threads. En producción, 3. |
| `RLEDGER` | El binario de rustledger. Por defecto, `rledger` en el PATH. |

## Desplegar

La app corre en un servidor con Kamal 2. `config/deploy.yml` es el deploy del
autor: el servidor, el host, la imagen, el volumen `/data` y el límite de
memoria. Para tu copia, cambia los valores que nombra el comentario al inicio
de ese archivo. Kamal construye la imagen en tu máquina, para amd64, y la
sube a un registro de contenedores.

`.kamal/secrets` pide los secretos a 1Password con el CLI `op` en cada
deploy. Para tu copia, cambia la cuenta y el item, o usa otro adaptador de
Kamal. Nada secreto vive en el repo.

La imagen usa la zona horaria de la Ciudad de México (`TZ` en el
`Dockerfile`). Las corridas muestran las horas en esa zona, y "hoy" cambia a la
medianoche de esa zona. Para otra zona, cambia `TZ`.

Para desplegar:

1. Desbloquea la app de 1Password.
2. Corre `kamal deploy`.

Un deploy tarda unos 40 segundos. Si un deploy falla y deja un lock, corre
`kamal lock release`.

La primera vez:

1. Clona el repo del ledger en `/data/ledger`, dentro del volumen del
   servidor. El primer arranque lo mueve a `/data/ledgers/<id>/repo`.
2. Corre `kamal setup` en lugar de `kamal deploy`.

Una instalación de antes de la base de datos tiene `/data/ledger`,
`jobs.jsonl`, `incoming/` y `pdfs/` sueltos en el volumen. Antes del primer
deploy con la base de datos, copia `/data` a la laptop, pon `ADMIN_EMAIL` y
`DATA_DIR`, y detén la app con `kamal app stop`. Después corre
`kamal deploy`. El arranque crea el admin, registra el ledger y mueve cada
archivo a `/data/ledgers/<id>/`. Los PDF del bucket se quedan donde están.

Para correr un comando en el contenedor de producción:

```bash
kamal app exec --reuse '<comando>'
```

### Qué necesita un deploy

Un cambio en el código de la app, en un prompt o en el modelo necesita un
deploy. Un cambio en las reglas o en las cuentas es un commit en el ledger.
La app lee esos archivos en cada request y en cada corrida.

El servidor recibe un commit del ledger en la siguiente corrida. El botón
"Actualizar" de los reportes lo trae de inmediato. Este comando hace lo
mismo:

```bash
kamal app exec --reuse 'bundle exec ruby -Ilib -e "require %q(dineritos); Dineritos::Ledger.all.each { |l| Dineritos::LedgerRepo.for(l).pull }"'
```

### Respaldos

Cada deploy instala en el servidor un respaldo diario al bucket, con la base
de datos y el git de cada ledger. [restore.md](restore.md) explica el
respaldo y cómo restaurarlo.

### La imagen en la laptop

Con Docker no necesitas Ruby. El contenedor corre como el usuario `app`. El
directorio que montas en `/data` debe ser de ese usuario, o estar abierto a
todos. Si el volumen todavía no tiene un ledger, crea `/data/ledger` antes
con `bin/new-ledger`. El primer arranque lo adopta.

```bash
docker build -t dineritos .
mkdir -p ~/.local/share/dineritos && chmod 777 ~/.local/share/dineritos
docker run --rm -p 9292:9292 -v ~/.local/share/dineritos:/data \
  -e SESSION_SECRET="$(openssl rand -hex 64)" -e APP_URL=http://localhost:9292 \
  -e DATA_DIR=/data -e ADMIN_EMAIL=yo@example.com -e OPENAI_API_KEY=... dineritos
```

Sin `POSTMARK_API_TOKEN`, el enlace para entrar sale en la salida del contenedor.

## Subir desde el iPhone

Un atajo de iOS manda un PDF desde la hoja de compartir de otra app, por
ejemplo la app de tu banco. El PDF espera en Subidas hasta que lo
confirmas, salvo el estado de cuenta que la cuenta espera (ver
[Sin confirmar](#sin-confirmar)).

1. En la app, abre el ledger, luego "Configuración" → "Conexiones", y crea un
   token en "Shortcuts de iOS". La página muestra el token una sola vez: cópialo.
2. En la app Atajos, crea un atajo que recibe PDF de la hoja de compartir.
   Para cada PDF, el atajo hace este request con la acción "Obtener
   contenido de URL" (Get Contents of URL):

   ```
   POST https://<tu host>/api/upload
   Authorization: Bearer <tu token>
   Cuerpo: formulario, con el PDF en un campo de tipo archivo llamado pdf
   ```

3. Al final, el atajo abre `https://<tu host>/inbox`.

Cada subida va al ledger de su token. Para subir a otro ledger, crea un token
en ese ledger. "Revocar" cierra un token: el atajo que lo usa recibe `401`.

La respuesta siempre es JSON, porque al atajo le cuesta leer el status:

- `202` y `{"inbox": "https://…/inbox"}`: el PDF está en Subidas.
- `401` y `{"error": "Token inválido"}`: falta el token, no es correcto,
  está revocado o es un token para leer.
- `422` y `{"error": "…"}`: el archivo no es un PDF.

Para ver los errores en el teléfono, toma el valor `error` del diccionario.
Si tiene valor, muestra una alerta con él.

Subidas clasifica cada PDF en segundo plano y se actualiza sola mientras
clasifica. Cada PDF muestra la cuenta y el periodo que encontró, con un botón
para procesarlo. "Corregir" ("Llenar a mano" si no lo identificó) abre una hoja
con el PDF junto a la cuenta y el periodo, para cambiarlos. Con dos o más PDF
en "▲ por confirmar", "Procesar los listos" los procesa todos. Un PDF con otro
▲ o con ■ necesita tu revisión: no se identificó, ya existe, está repetido, no se clasificó o su corrida falló. Descartar, en la hoja, pregunta
una vez más y borra el PDF.

#### Una cuenta nueva

Un PDF de una cuenta que el ledger no tiene dice "▲ cuenta nueva". "Confirmar"
muestra lo que la app encontró: el banco, el tipo, los últimos cuatro dígitos y
el periodo. Ahí le pones nombre a la cuenta. "Algo no está bien" cambia esos
datos, o elige una cuenta que ya tienes, por ejemplo si el banco te repuso la
tarjeta. Al confirmar, la app da de alta la cuenta y procesa el PDF, junto con
los otros PDF pendientes que terminan en los mismos dígitos.

Solo funciona con cuentas de débito y tarjetas de crédito. Una inversión se da
de alta a mano (ver [ledger.md](ledger.md#editar-las-cuentas)).

#### Un estado de cuenta que ya existe

Si el estado de cuenta ya existe, el botón dice "Sobrescribir". En la hoja,
marca "Sobrescribir si ya existe" antes de Procesar o de "Guardar solo el PDF".
Sin la marca, la hoja se abre otra vez y te dice qué estado de cuenta ya
existe. Mientras una corrida trabaja, otro PDF del mismo estado de cuenta dice
"repetido" y no se procesa hasta que la corrida termina. Si un PDF no se
clasificó, por ejemplo por un error del modelo, "Clasificar otra vez" le
pregunta de nuevo al modelo.

Al llegar al límite del mes, Subidas lo dice arriba, y hasta el día 1 no
ofrece los botones que usan el modelo. "Guardar solo el PDF" sigue ahí.

### Sin confirmar

La app procesa sola un PDF por confirmar cuando es el estado de cuenta que
la app espera de esa cuenta:

- La cuenta tiene día de corte. El primer estado de cuenta que confirmas lo
  guarda.
- El periodo es el último que cerró la cuenta.
- La fecha de corte del PDF es el día de corte o el día siguiente. Un banco
  mueve el corte cuando cae en día inhábil.

Un PDF que se llama `Clave YYMM.pdf` no necesita esas fechas. En los dos casos,
la app no procesa nada si ya hay una corrida de ese estado de cuenta o si
llegaste al límite del mes.

Si un PDF no pasa, espera en Subidas con la razón, por ejemplo "No se
procesó solo: el último periodo cerrado es 2607". Un estado de cuenta viejo,
para llenar un hueco, siempre espera tu confirmación.

Mientras su corrida trabaja, el PDF se queda en Pendientes con
"○ en cola" o "corriendo", con una cuadrícula que se mueve, y "Ver corrida"
lleva a la corrida. Cuentas muestra lo mismo en la celda de ese estado de
cuenta, y se actualiza sola hasta que la corrida termina. Subidas también se
actualiza sola, salvo mientras una hoja está abierta. Cuando la corrida
termina, el PDF pasa a Anteriores y dice qué sigue: "N por revisar" con
Revisar, "listo" con "Ver", o "falló". Esto también vale para
un PDF que procesas con Procesar.

## Preguntarle a Claude

Claude puede leer tu ledger: en qué se fue el mes, si es más de lo normal,
cuánto pagaste de intereses, cuánto vale lo que tienes. La app es un servidor
MCP en `/api/mcp`, y Claude lo usa como un conector personalizado. Claude solo
lee: ninguna herramienta cambia el ledger.

1. En "Configuración" → "Conexiones", crea un token en "MCP", y cópialo.
2. En Claude, agrega un conector personalizado con la URL
   `https://<tu host>/api/mcp`. Elige entrar con una clave de API, pega el
   token y mándalo como `Authorization: Bearer`.
3. En una conversación, activa el conector y pregunta.

Claude llama a la app desde los servidores de Anthropic, así que la app tiene
que estar en internet, en el puerto 443. Un token para leer no sube nada, y
uno para subir no lee nada. "Revocar" le quita el acceso a Claude.

Las herramientas:

| Herramienta | Qué contesta |
|---|---|
| `contexto` | La fecha de hoy, las cuentas y hasta qué día llegan los datos de cada una. |
| `resultados` | El total de cada cuenta de ingreso y de gasto entre dos fechas, en MXN. |
| `balance` | El saldo de cada cuenta en un día, en MXN a valor de mercado. |
| `movimientos` | Los movimientos de una cuenta entre dos fechas, en páginas de 500. |
| `consulta` | El resultado de una consulta `SELECT` de BQL sobre todo el ledger. |

Los datos de una cuenta llegan hasta el cierre de su último estado de cuenta,
no hasta hoy. Las cifras de `resultados` y de `balance` son las mismas que las
de los reportes. Lo que Claude lee pasa por Anthropic: aplican los ajustes de
privacidad de tu cuenta de Claude.

## Bajar tus facturas del SAT

Facturas muestra tus CFDI: las facturas que emitiste y recibiste, tus recibos
de nómina y tus constancias de retenciones (intereses, dividendos). El SAT los
entrega con su servicio de Descarga Masiva, que pide tu e.firma. Por eso
`bin/cfdi` corre en tu computadora: baja los documentos del SAT y los sube a
Dineritos.

La app no guarda tu e.firma ni su contraseña, y no las recibe. A Dineritos solo
llegan los XML.

### Antes de empezar

1. En Configuración → General, escribe tu RFC. El ledger solo acepta los documentos que
   ese RFC emitió o recibió. Con facturas guardadas, el RFC ya no se puede
   cambiar.
2. En "Configuración" → "Conexiones", crea un token en "Facturas del SAT". Ese
   token sube facturas y lee una sola cosa: la fecha de tu última factura. No
   sube estados de cuenta.
3. Ten Ruby 3.2 o más nuevo. `bin/cfdi` no usa gemas.
4. Si guardas tu e.firma en 1Password, instala su
   [línea de comandos](https://developer.1password.com/docs/cli) (`op`).

### La primera vez

```bash
bin/cfdi
```

Hace cuatro preguntas y revisa cada respuesta en el momento. En las de sí o no
y en las listas, Enter toma la opción marcada y las flechas la cambian:

1. La dirección de tu Dineritos. Propone la de `config/deploy.yml`, y Enter la
   acepta.
2. Tu e.firma. Si está en 1Password, dices una parte del nombre del elemento, y
   `bin/cfdi` encuentra ahí el certificado (.cer), la llave (.key) y la
   contraseña. Si no, das las rutas de los dos archivos, y la contraseña te la
   pide en cada corrida. Luego abre la llave, para confirmar que todo coincide.
3. El token de Dineritos: su lugar en 1Password, o el token mismo. Revisa que
   el ledger del token sea el de tu RFC.
4. La carpeta donde se guardan los zips del SAT.

Las respuestas quedan en `~/.config/dineritos/cfdi.json`. Ahí no está tu
e.firma ni su contraseña: solo las rutas o los lugares de 1Password. Un token
que no está en 1Password sí queda en ese archivo, que solo tú puedes leer.

Al final ofrece una prueba con el SAT: pide la lista (Metadata) de la última
semana, que no gasta nada. `bin/cfdi configurar` hace las preguntas otra vez.

### Cada semana

```bash
bin/cfdi
```

Con 1Password, lo único que haces es desbloquearlo. Cada corrida:

1. Pregunta a Dineritos la fecha de tu última factura recibida, emitida y
   constancia de retenciones. Pide al SAT desde tres días antes de esa fecha,
   porque una factura puede timbrarse hasta 72 horas después, y hasta ayer. Si
   el ledger no tiene documentos, pide seis años, que es lo más que el SAT
   entrega.
2. Presenta una solicitud por cada tipo y muestra cómo va cada una: qué pasa,
   cuánto lleva y cuándo vuelve a consultar. El SAT tarda de segundos a días.
3. Baja los zips y los guarda en tu carpeta.
4. Sube cada XML a Dineritos, con una barra que dice cuántos van, a qué ritmo y
   cuánto falta, y lista los documentos nuevos.

Toda la corrida es una sola pantalla que se actualiza en su lugar, con el
tiempo de cada paso. Si mandas la salida a un archivo, cada paso es una línea.

Puedes detenerlo con Ctrl-C. La siguiente corrida continúa con las solicitudes
que esperan, no presenta otras, y sube lo que haya quedado sin subir. Si el SAT
tardó más de un minuto, macOS te avisa cuando termina.

**El SAT entrega los XML de las mismas fechas dos veces, y nunca más.** Por eso
`bin/cfdi` guarda los zips, no pide dos veces las mismas fechas y no vuelve a
bajar un zip que ya tiene. El servicio no entrega los PDF.

### Subir XML que ya tienes

```bash
bin/cfdi subir ~/cfdi/*.zip una-carpeta
```

Acepta zips y carpetas con `.xml`. Al final dice cuántos documentos son nuevos,
cuántos ya estaban y cuántos rechazó la app, con la razón de cada uno. Un
documento que ya está no cambia nada, así que puedes subir lo mismo otra vez.

La app guarda el XML de cada documento en el bucket, junto a los PDF, y en su
base de datos lo que usa la página: las partes, las fechas, los importes, los
impuestos retenidos y cada concepto. Un recibo de nómina cuenta en el año de su
fecha de pago, y una constancia de retenciones en el ejercicio que declara.

Lo que falta: la app todavía no sabe si un documento se canceló después de
subirlo, y no hace el PDF de una factura.

## Una corrida que falla

La página de la corrida muestra el error y la salida completa. En Cuentas,
"falló" lleva a esa página. El PDF se queda en `/data/ledgers/<id>/incoming/<hex>/`. Si
el PDF sigue ahí, la subida también vuelve a Pendientes con "■ falló", con la
cuenta y el periodo que elegiste. Reintentar la corre otra vez.

Si la corrida falló en la extracción, por ejemplo por el límite de uso del
modelo, la página muestra "Reintentar". El botón corre la misma subida otra
vez, sin subir el PDF de nuevo. Aparece solo con estas condiciones:

- El PDF sigue en el servidor.
- La cuenta existe.
- La app tiene la llave del modelo, y no llegaste al límite del mes.
- Ese estado de cuenta todavía no existe, y no hay otra corrida de él.

Si no aparece, sube el PDF otra vez. En Subidas, Descartar borra una
subida que ya no sirve. Una corrida que falla después de la extracción ya no
tiene el PDF. Su directorio se queda, y nada lo borra.
