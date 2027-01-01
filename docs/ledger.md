# El ledger

El ledger es tu repo de git, privado. Guarda las transacciones, la
configuración de las cuentas y las reglas. La app lee la configuración en
cada request y en cada corrida, así que un cambio en el ledger no necesita un
deploy. Los prompts son de la app, no del ledger (ver
[Los prompts](#los-prompts)).

## Las tres copias

| Copia | Dónde | Quién escribe |
|---|---|---|
| Laptop | Tu clon en la laptop | Tú, a mano. Haz pull con rebase antes de cada push. |
| Servidor | `/data/ledgers/<id>/repo` en el contenedor | La app. Cada corrida hace pull con rebase al empezar, y commit y push al terminar. Los editores de la app hacen commit y push al guardar. |
| GitHub | origin | Nadie de forma directa. |

Antes de cada push, la app hace pull con rebase otra vez. Así integra lo que
llegó mientras la corrida trabajaba. Si el rebase encuentra un conflicto, la
app lo aborta y la corrida falla. El commit se queda en el servidor.

## Crear un ledger

1. Corre `bin/new-ledger <directorio>`.
2. Para el servidor, crea un repo privado en GitHub.
3. Agrega el remoto y haz push:

   ```bash
   git -C <directorio> remote add origin git@github.com:<usuario>/<repo>.git
   git -C <directorio> push -u origin main
   ```

4. En la laptop, pon la ruta en `LEDGER_REPO` de `.env`.
5. En el servidor, clona el repo en `/data/ledger`. El primer arranque de la
   app lo mueve a `/data/ledgers/<id>/repo`.
6. Sube un estado de cuenta. La app reconoce la cuenta y la da de alta cuando
   la confirmas.

`bin/new-ledger` crea los archivos iniciales y hace el primer commit. Con eso ya puedes correr la app en la laptop. Sobre un ledger
que ya existe, el mismo script agrega solo lo que falta (ver
[setup.md](setup.md#si-ya-tienes-un-ledger)).

Con un remoto, cada corrida hace `git pull --rebase` al empezar y `git push`
al terminar. Sin remoto, la corrida no hace ninguno de los dos, y cada commit
se queda en tu clon.

## El layout del repo

```
main.beancount                # el archivo principal: las opciones, los opens y un include por estado de cuenta
config/accounts.yaml          # las cuentas
config/rules/<Key>.yaml       # las reglas, un archivo por cuenta
accounts/<Key>/<Key> YYMM.beancount   # un estado de cuenta, con su .json al lado
```

El nombre de un estado de cuenta es la clave de la cuenta, un espacio y el
periodo como `YYMM`. El periodo es el mes que tiene la mayoría de los días del
estado de cuenta. Un estado de AMEX del 4 de agosto al 3 de septiembre es
`2608`.

`main.beancount` es el único archivo que la app conoce por nombre. Para otro
nombre, pon `LEDGER_MAIN_FILE` antes del primer arranque, que lo guarda en la
base de datos. La app le agrega un `open` cuando das de alta
una cuenta o cuando abres una desde Revisar, y un `include` cuando procesa un
estado de cuenta. Si el repo tiene un `account_opens.beancount`, los `open`
van ahí.

Los reportes leen el archivo principal con rustledger. Las transacciones
sueltas, los precios y las aserciones de saldo pueden ir ahí o en archivos
aparte con su propio `include`. A Beancount no le importa en qué archivo está
cada entrada.

La app muestra en cada página el nombre del ledger, que se cambia en
Configuración → General. También escribe ese nombre como `option "title"` en el archivo
principal, para que Fava y las otras herramientas muestren el mismo. La app
nunca lee esa línea: si la cambias a mano, el próximo cambio de nombre la
reemplaza.

En el bucket, los PDF viven en `frijolero/accounts/<Key>/<Key> YYMM.pdf`. Todo
va bajo el prefijo `frijolero/`, así que otras apps pueden usar el mismo
bucket.

## config/accounts.yaml

Cada bloque es una cuenta. La clave es el nombre del directorio en
`accounts/` y el prefijo de cada archivo de esa cuenta.

```yaml
AMEX:
  beancount_account: "Liabilities:AMEX"
  openai_prompt_type: default
  description: "Amex credit card (tarjeta de crédito), MXN"
  cutoff_day: 3

Alpaca:
  beancount_account: "Assets:Investments:Alpaca"
  openai_prompt_type: alpaca
  converter_type: alpaca
  dividend_account: "Income:Dividends:Alpaca"
  payee: "Mi asesor"

Plata Banco:
  beancount_account: "Assets:Plata:Cuenta"
  openai_prompt_type: multi
  converter_type: multi
  accounts:
    Plata Cuenta: "Assets:Plata:Cuenta"
    Ahorro Flexible: "Assets:Plata:Ahorro"

Old Card:
  beancount_account: "Liabilities:OldCard"
  openai_prompt_type: default
  closed: true
```

| Campo | Uso |
|---|---|
| `beancount_account` | La cuenta de Beancount donde la app registra las transacciones. |
| `openai_prompt_type` | El directorio de `prompts/` de la app que extrae este tipo de estado de cuenta. |
| `converter_type` | El pipeline: `cetes_directo`, `fintual`, `alpaca` (o `plata`, su nombre viejo) o `multi`. Sin este campo, el pipeline es Default. Solo Default y Multi usan reglas. |
| `accounts` | Solo Multi. Mapea cada nombre impreso a su cuenta de Beancount (ver la sección de Multi). |
| `description` | La pista que recibe el clasificador. Si falta, el clasificador usa la clave. |
| `cutoff_day` | El día del mes en que cierra el estado de cuenta. Sin este campo, el último día del mes. La corrida lo llena la primera vez que ve un periodo impreso, y nunca lo sobrescribe. |
| `closed` | Con `true`, la cuenta sale de la tabla de Cuentas y del clasificador. Su historial sigue en su página, que Cuentas liga al final. |

Un estado de cuenta que cierra en `cutoff_day` pertenece al mes de 15 días
antes del cierre. Cuentas y el clasificador usan la misma regla.

Los pipelines CetesDirecto, Fintual y Alpaca registran intereses, impuestos y
ganancias en otras cuentas. Los campos que siguen nombran esas cuentas. Cada
uno es opcional. Sin él, la transacción va a `Income:FIXME` o
`Expenses:FIXME`.

| Campo | Pipelines | Uso |
|---|---|---|
| `counterpart_account` | CetesDirecto, Fintual | La cuenta de donde sale el efectivo y a donde vuelve. Si subes los estados de cuenta del banco, usa `Assets:Transfers` (ver [Transferencias entre tus cuentas](rules.md#transferencias-entre-tus-cuentas)). |
| `interest_account` | Los tres | Intereses. |
| `tax_account` | CetesDirecto, Fintual | El ISR retenido. |
| `gains_account` | Los tres | Ganancias y pérdidas de capital. |
| `dividend_account` | Fintual, Alpaca | Dividendos. |
| `fees_account` | Alpaca | Comisiones. |
| `withholding_account` | Alpaca | El impuesto retenido en el extranjero. |
| `opening_account` | Alpaca | La contraparte de una posición transferida desde otro broker. |
| `payee` | Alpaca | El nombre en cada transacción. Sin él, `Alpaca`. |

### Editar las cuentas

- La pestaña Configuración de una cuenta (`/accounts/<Key>/config`) edita
  solo el bloque de esa cuenta. Los comentarios del resto del archivo quedan
  igual.
- `accounts.yaml`, en Archivos (`/accounts/yaml`),
  edita todo el archivo.
- "Nueva cuenta" (`/accounts/new`) da de alta una cuenta del pipeline Default.

Las cuentas de los otros pipelines necesitan más cuentas de Beancount. Dalas
de alta en el archivo completo. Los dos editores tienen números de línea y
completan los nombres de las cuentas abiertas del ledger.

### Multi

Multi lee un estado de cuenta que cubre varias cuentas del mismo banco, cada
una en su sección "Movimientos de <nombre>". `accounts` mapea cada nombre
impreso a una cuenta de Beancount. La app registra cada movimiento desde la
cuenta de su sección.

Un traspaso entre esas cuentas aparece dos veces, una vez por sección. Una
regla puede mandar un movimiento a la otra cuenta del mismo estado de cuenta.
Ese movimiento se queda, y la app descarta su espejo: el movimiento de la
otra cuenta con la misma fecha y el monto opuesto.

## Los saldos

Cada estado de cuenta de Default y de Multi termina con una línea `balance`
con el saldo al corte del PDF:

- En Amex, "Saldo al corte".
- En otras tarjetas, "Pago para no generar intereses".
- En una cuenta de banco, "Saldo Final".
- En Multi, una línea por sección.

```beancount
; El saldo al corte del PDF, contado antes del día del corte (docs/ledger.md)
2026-11-03 balance Liabilities:Amex  -1,004.20 + 4.20 MXN
```

Si el ledger no suma ese saldo, Cuentas muestra "saldo no cuadra" con la
diferencia. Busca ese monto en el PDF: un movimiento que falta, o uno
duplicado. La corrida no falla.

- La línea va en el día del corte. Beancount revisa un `balance` antes de los
  movimientos de su día. Por eso la línea resta los movimientos del estado de
  cuenta con fecha del corte o posterior. El primer número es el del PDF.
- El estado de cuenta siguiente puede traer un cargo con fecha anterior al
  corte. Por ejemplo, Amex cobra un cargo de Amazon un mes tarde. Cuando llega
  ese estado, la app escribe otra vez la línea del estado anterior, con ese
  cargo. Si editaste esa línea a mano, la app reemplaza tu edición.
- Sin `cutoff_day`, no hay línea. La corrida lo guarda la primera vez que el
  PDF imprime el periodo.
- Si antes de ese estado de cuenta falta un mes, la app lo dice: "el saldo no
  cuadra por 3,450.00 MXN porque falta octubre 2026". Sube ese PDF. Después de
  un mes que falta, tampoco cuadran los saldos siguientes.
- Si el saldo anterior del PDF más los movimientos no da el saldo al corte, a la
  app le faltó un movimiento o leyó mal uno: "el saldo no cuadra porque sus
  movimientos no suman lo que dice el PDF". Revisar también lo dice, arriba de
  los movimientos. Solo pasa con los estados de cuenta que la app lee desde que
  lee el saldo anterior.
- CetesDirecto y Alpaca escriben sus propios saldos. Fintual no escribe saldos.

### El saldo inicial

El primer estado de cuenta de una cuenta nueva también escribe con cuánto
empezó: el saldo anterior que imprime el PDF o, si no lo imprime, el saldo al
corte menos los movimientos. Va junto a los `open`:

```beancount
; Saldo inicial de Assets:Zeus, según el estado de cuenta más viejo de Zeus (docs/ledger.md)
2026-11-01 * "Saldo inicial"
  Assets:Zeus  18,450.00 MXN
  Equity:Saldos-iniciales
```

- La fecha es el primer día del periodo, o la de un movimiento anterior. Si el
  `open` de la cuenta es posterior, la app lo mueve a ese día.
- Cuando subes un estado de cuenta más viejo, la app calcula otra vez el monto
  y mueve las dos fechas. Si editaste esas líneas a mano, reemplaza tu edición.
- Solo pasa en una cuenta de Default o de Multi que no tenía estados de cuenta
  ni movimientos en el ledger. En las demás, el saldo inicial es tuyo. Para
  que la app deje de tocar uno que escribió, borra el comentario.
- Si el PDF no imprime su saldo anterior y a ese estado de cuenta le falta un
  movimiento, la diferencia queda aquí.

## El tipo de cambio

Si el ledger tiene montos en dólares, cada corrida agrega el tipo de cambio de
los meses cerrados que faltan. Es el FIX del Banco de México, con fecha del
último día del mes:

```beancount
2026-10-31 price USD  18.7861 MXN
```

- Si el mes termina en fin de semana o en día feriado, la línea lleva el
  último FIX anterior.
- Las líneas van en `prices.beancount`, si el ledger lo incluye, o en el
  archivo principal.
- La app sigue desde el último `price USD` en pesos. No cambia los que ya
  están ni llena huecos anteriores.
- Si el Banco de México no responde, la corrida sigue y su log lo dice. La
  siguiente corrida lo intenta otra vez.
- Necesita `BANXICO_TOKEN` (ver [setup.md](setup.md#variables-de-entorno)).

## Los grupos de Balance general

El Resumen de Balance general acomoda cada cuenta por su nombre y por
`config/accounts.yaml`:

| Grupo | Cuentas |
|---|---|
| Inversiones | Las que están bajo `Assets:Investments` |
| Efectivo | Las demás de `Assets` que tienen estado de cuenta en `accounts.yaml` |
| Otros | `Assets:Accounts-Receivable` (lo que te deben) y `Assets:Transfers` |
| Bienes | El resto de `Assets`: casas, coches |
| Deudas | `Liabilities` |

Una cuenta de inversión con otro nombre, como `Assets:Cetes`, sale en Efectivo.

## Los prompts

Los prompts están en `prompts/<tipo>/` de este repo, iguales para todos los
ledgers. La app paga el modelo, así que la app escoge los modelos. Un cambio
en un prompt es un deploy, no un commit en el ledger.

Cada `openai_prompt_type` apunta a un directorio con tres archivos:

- `spec.json`: el modelo y el formato de salida.
- `instructions.txt`: el prompt del sistema.
- `schema.json`: el esquema JSON estricto de la respuesta.

El modelo de `spec.json` debe ser del proveedor de `LLM_PROVIDER`:

| Proveedor | Extraer | Clasificar (`classify`) |
|---|---|---|
| `openai` | `gpt-6.1-sol` | `gpt-5.4-mini` |
| `anthropic` | `claude-opus-5` | `claude-haiku-4-5` |

Con `LLM_PROVIDER=anthropic`, cambia el `model` de cada `spec.json`. Los
demás campos de `spec.json` van tal cual a la API del proveedor.
`reasoning` es de OpenAI. `max_tokens`, `thinking` y `output_config` son de
Anthropic. El esquema es el mismo para los dos. Anthropic exige
`additionalProperties: false` en cada objeto, y los esquemas estrictos de
OpenAI ya lo traen.

El directorio `classify` tiene el prompt que lee la cuenta y el periodo de un
PDF subido. La app llena su lista de cuentas desde `accounts.yaml` en cada
llamada.

Los prompts genéricos son `classify`, `default`, `multi` y `alpaca`. Los
demás son para un banco o una casa de bolsa en particular: `bbva`, `cetes`,
`fintual` y `plata`. Un prompt nuevo es un directorio más en `prompts/` y un
deploy. La forma de cuenta nueva ofrece esos directorios. Un ledger de antes
todavía tiene `config/prompts/`, pero la app ya no lo lee.

Cada llamada al modelo guarda una fila de uso con su costo en dólares, a
nombre del dueño del ledger. Los precios están en `lib/usage.rb`.

## Las cuentas de CETES Directo

El pipeline `cetes_directo` lleva cada instrumento en su propia subcuenta, con
`"FIFO"`: `Assets:Investments:CetesDirecto:CETES-280412`. El efectivo está en
`<cuenta>:Cash`. Declara esa cuenta en `account_opens.beancount`. El pipeline
abre y cierra las cuentas de los instrumentos.

- Un vencimiento registra como interés la diferencia contra el costo, igual
  que el estado de cuenta. Así, el interés de un año en el ledger es el
  "Intereses acumulados del ejercicio" del estado.
- El estado de resultados muestra solo lo realizado: cupones, vencimientos y
  ventas de BONDDIA. El cambio del valor de mercado aparece en el balance
  general, en "Ganancias no realizadas".
- La app escribe su lado de cada transferencia al banco, y el estado del banco
  tiene el otro lado. Con `counterpart_account: Assets:Transfers` y la regla
  del banco a la misma cuenta, los dos lados se quedan (ver
  [Transferencias entre tus cuentas](rules.md#transferencias-entre-tus-cuentas)).
- El primer estado de cuenta necesita una entrada de apertura con los títulos
  y su costo, porque la tabla de apertura no imprime el costo.

## Las cuentas de Alpaca

El pipeline `alpaca` lee los estados de cuenta mensuales de Alpaca, la casa de
bolsa detrás de varios asesores. El pipeline abre y cierra la cuenta de cada
commodity, con `"FIFO"`. No declares esas cuentas en
`account_opens.beancount`.

Una posición puede cerrarse y volver a abrirse en un mes posterior. En ese
caso, Beancount marca un error porque la cuenta se abre dos veces. Para
corregirlo, borra el `close` anterior y el `open` posterior.
