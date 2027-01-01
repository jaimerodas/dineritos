# Las reglas

Una regla clasifica una transacción por su descripción. Le pone un `payee`,
una `narration` y una cuenta de gastos o ingresos. Una transacción sin regla
queda en `Expenses:FIXME`, y la página del estado de cuenta la marca como
"sin clasificar". El botón "Revisar", junto al título, dice cuántas faltan y
abre Revisar (ver
[Revisar los movimientos sin clasificar](#revisar-los-movimientos-sin-clasificar)).

Solo las cuentas de los pipelines Default y Multi usan reglas. Las cuentas de
CetesDirecto, Fintual y Alpaca no tienen archivo de reglas ni editor.

Un ledger nuevo ya abre `Expenses:FIXME`, así que un movimiento sin clasificar
no es un error. En un ledger anterior sin ese `open`, cada uno sale también en
Errores. Para que no salga, agrega `2000-01-01 open Expenses:FIXME` junto a tus
otros `open`.

Las cuentas de gastos y de ingresos son tus categorías. Después de
confirmar la primera cuenta de un ledger nuevo, una página te deja elegirlas: trae las más comunes, y ahí quitas, cambias o
agregas. "Luz, agua y gas" queda como `Expenses:Luz-agua-y-gas`. Si la saltas,
el Dashboard la ofrece mientras el ledger no tenga ninguna categoría. Después,
Revisar abre cualquier otra (ver [Una cuenta que no existe](#una-cuenta-que-no-existe)).

## El archivo

Cada cuenta tiene un archivo, `config/rules/<Key>.yaml`, en el ledger. La
clave es la misma de `accounts.yaml`, con espacios:
`config/rules/BBVA TDC.yaml`.

```yaml
start_with:
  # La descripción empieza con el patrón.
  AMAZON WEB SERVICES:
    payee: Amazon
    narration: AWS
    account: Expenses:Subscriptions

  # `when` agrega una condición: el monto exacto.
  NETFLIX:
    when:
      amount: -149
    payee: Netflix
    account: Expenses:Subscriptions

  # Una lista prueba cada `when` en orden. La entrada sin `when` es la de respaldo.
  TRANSFERENCIA:
    - when:
        amount: -15000
      payee: Landlord
      narration: Rent
      account: Expenses:Housing:Rent
    - payee: Transfer
      account: Expenses:Misc

include:
  # La descripción contiene el patrón en cualquier parte.
  GROCERY:
    account: Expenses:Food:Groceries
```

Hay dos secciones. `start_with` compara el inicio de la descripción.
`include` busca el patrón en toda la descripción. Cada entrada puede llevar
`payee`, `narration` y `account`. Los tres son opcionales.

La app aplica todas las reglas que coinciden, en este orden: las de
`start_with` en el orden del archivo, y después las de `include`. Una regla
posterior sobrescribe solo los campos que define. Así, una regla de `include`
puede poner la cuenta y dejar el `payee` de una regla de `start_with`.

La única condición es `when.amount`. Compara el monto exacto, con signo. Un
cargo es negativo.

## La fecha en la narración

Una `narration` puede llevar la fecha de la transacción. Sirve para un pago que
se repite cada mes, como la renta o un salario:

```yaml
include:
  Maria Fernandez:
    payee: Casera
    narration: Renta %B %Y        # "Renta Enero 2026"
    account: Expenses:Casa:Renta
```

| Código | Da | Ejemplo |
|---|---|---|
| `%B` | El mes | Enero |
| `%b` | El mes, en tres letras | Ene |
| `%m` | El mes, en dos dígitos | 01 |
| `%Y` | El año | 2026 |
| `%y` | El año, en dos dígitos | 26 |
| `%d` | El día, en dos dígitos | 05 |

- La fecha es la del movimiento, no la del mes que pagas. Una renta de mayo
  que pagas el 30 de abril dice "Renta Abril 2026". Corrige esa narración a
  mano: "Aplicar reglas" no la cambia después.
- La regla toma todos los movimientos que coinciden con el patrón. Si a la
  misma persona le haces otros pagos, limita la regla con `when.amount`.
- Solo la `narration` lleva códigos. El `payee` queda como lo escribes.
- Cualquier otro `%` queda igual: "IVA 16%" no cambia.

## Transferencias entre tus cuentas

Un pago de BBVA a tu tarjeta Amex aparece en los dos estados de cuenta: como
cargo en BBVA y como abono en Amex. Si la regla de cada lado apunta a la otra
cuenta, el pago queda dos veces en el ledger. Por eso, las reglas de los dos
lados apuntan a `Assets:Transfers`:

```yaml
# config/rules/BBVA.yaml
start_with:
  AMERICAN EXPRESS:
    narration: Pago TDC Amex
    account: Assets:Transfers

# config/rules/AMEX.yaml
start_with:
  PAGO RECIBIDO, GRACIAS:
    narration: Pago TDC Amex
    account: Assets:Transfers
```

El cargo de BBVA mete el dinero a `Assets:Transfers` y el abono de Amex lo
saca. Cuando los dos estados de cuenta están en el ledger, la cuenta queda en
cero. Cada estado de cuenta conserva todos sus movimientos, igual que el PDF, y
no hay nada que borrar a mano.

Si la cuenta no queda en cero, a una transferencia le falta un lado: el otro
estado de cuenta todavía no llega, o los montos no son iguales. El Dashboard lo
dice con "Transferencias sin pareja" y lleva al diario de la cuenta. Ahí el
saldo después de cada movimiento muestra cuál es.

- Una cuenta de inversión (CetesDirecto, Fintual) no tiene reglas. Su
  `counterpart_account` en `accounts.yaml` es `Assets:Transfers`.
- Un pago a una cuenta de la que no subes estados de cuenta, como un crédito,
  apunta a esa cuenta. Ahí no hay un segundo lado.
- Las dos partes deben estar en la misma moneda.
- Un ledger nuevo ya abre `Assets:Transfers`. En un ledger anterior, agrega
  `2000-01-01 open Assets:Transfers` junto a tus otros `open`.

### El pago de una tarjeta, en Revisar

Un pago a tu tarjeta de crédito no es un gasto: los gastos son las compras, y
esas están en el estado de cuenta de la tarjeta. Si ninguna regla lo clasifica,
elige en Cuenta una de estas frases:

| Estado de cuenta | Frase |
|---|---|
| Del banco, y la tarjeta está en la app | "Pago de" y el nombre de la tarjeta |
| Del banco, y la tarjeta no está en la app | "Pago de una tarjeta sin subir" |
| De la tarjeta | "Pago de esta tarjeta" |

La app escoge la cuenta. Usa `Assets:Transfers` si un estado de cuenta de la
tarjeta tiene o va a tener el pago. Si no, usa `Equity:Tarjetas-sin-subir`, que
la app abre sola. Lo que está ahí no cuenta como gasto ni en tu patrimonio, y el
Dashboard te pide el estado de cuenta de la tarjeta durante 60 días. Cuando lo
subes y eliges "Pago de esta tarjeta", las dos mitades se cancelan, si son del
mismo monto y tienen 7 días o menos entre ellas.

Un pago en `Equity:Tarjetas-sin-subir` no puede ser regla, porque el siguiente
ya puede tener el estado de cuenta de su tarjeta.

## Cuándo corren las reglas

La corrida aplica las reglas una vez, después de la extracción y antes de
escribir el archivo `.beancount`. Si la cuenta no tiene archivo de reglas, la
corrida no aplica nada.

El botón "Aplicar reglas", en Revisar, las aplica otra vez sobre el archivo
`.beancount`. El botón aparece solo cuando queda algo sin clasificar y la
cuenta tiene archivo de reglas. Ese paso toca solo las
transacciones que siguen en `Expenses:FIXME`, así que una edición a mano no
cambia. Las reglas no ven una transacción con la bandera `!`. Si algo cambió,
la app hace commit.

## El editor

La pestaña Reglas de la cuenta (`/accounts/<Key>/rules`) edita el archivo
completo. "Cómo escribir reglas" abre un resumen de este formato. El editor
tiene números de línea y colores.

Después de `account:`, el editor completa los nombres de las cuentas abiertas
del ledger. Escribe dos letras o más de la cuenta y presiona Tab para tomar la
primera sugerencia.

Al guardar, la app valida el YAML y prueba el archivo con el motor de reglas.
Si el archivo es inválido, la app no lo guarda y muestra el error. Si es
válido, la app hace commit con el mensaje `rules <Key>`.

## Revisar los movimientos sin clasificar

Revisar muestra los movimientos sin clasificar de un estado de cuenta en un
solo formulario. Es la forma rápida de clasificar muchos movimientos.

1. En el estado de cuenta, presiona "Revisar".
2. Revisa la cuenta de cada movimiento. La app ya llenó la que adivinó (ver
   [Cuentas sugeridas](#cuentas-sugeridas)). Si no es la correcta, presiona
   otra de las sugeridas o escribe la cuenta. Al escribir, la app sugiere las
   cuentas abiertas del ledger. No necesitas el nombre completo (ver
   [Escribir una categoría](#escribir-una-categoría)).
3. Si quieres, llena "Comercio o persona" (el payee) y "Nota" (la narración).
4. Si el comercio se repite, marca "Siempre". Abajo aparece "Cuando empiece
   con", el patrón de la regla: la descripción sin el RFC, la referencia ni el
   monto en dólares. Si es necesario, acórtalo. Con "Siempre", la narración puede llevar un código de
   fecha (ver [La fecha en la narración](#la-fecha-en-la-narración)): la regla
   guarda el código y el movimiento recibe su fecha.
5. Presiona "Guardar" o ⌘↩.

Lo que dejas vacío queda sin clasificar. Así, un cargo de Amazon puede esperar
hasta que lo revises en Amazon.

Al guardar, la app clasifica cada movimiento que llenaste y agrega las reglas
nuevas al final de `start_with`. Después aplica las reglas de la cuenta, las
viejas y las nuevas, a los movimientos que dejaste vacíos. Luego revisa el
ledger una vez y hace un solo commit, `Revisión <Key> YYMM`.

Si una fila tiene un error, la app no guarda nada. Marca la fila con el error
y conserva lo que escribiste. Si el estado de cuenta cambió mientras lo
revisabas, por una corrida o un pull, la app no guarda nada y muestra los
movimientos otra vez, como una página nueva.

### Dividir un movimiento

Un cargo puede ser de dos cuentas: una compra en la farmacia donde una parte es
para otra persona, o un pago de un crédito que es parte interés y parte
capital. "Dividir" saca una parte del movimiento.

1. En la fila del movimiento, presiona "Dividir". Abajo aparece una línea.
2. Escribe la cuenta y el monto de la parte. El monto es un número positivo,
   menor que el del movimiento.
3. Escribe en Cuenta la cuenta del resto. Bajo las partes, la app muestra con
   cuánto se queda.
4. Para una tercera parte, presiona "Dividir" otra vez. "Quitar" borra una
   línea antes de guardar.
5. Presiona "Guardar".

La app escribe una partida por cada parte, con su monto:

```beancount
2026-11-14 * "FARMACIA"
  Liabilities:Tarjeta          -850.00 MXN
  Expenses:Salud                520.00 MXN
  Assets:Por-cobrar:Alguien     330.00 MXN
```

- Si dejas Cuenta vacía, la parte se guarda y el resto queda sin clasificar.
- Un movimiento dividido no puede hacer una regla, así que "Siempre" no aparece
  en su fila.
- En "Ver", un movimiento dividido muestra cada cuenta con su monto.
- El formulario de una transacción (la pestaña Campos) también tiene "Dividir",
  en cada partida que tiene solo una cuenta y un monto. Ahí puedes dividir un
  movimiento que una regla ya clasificó.
- Para deshacer una división, edita el texto en la pestaña Beancount.
- "Sobrescribir" un estado de cuenta pierde las divisiones, como cualquier
  otra edición.

### Una cuenta en otra moneda

Un cargo en pesos puede pagar algo que está en dólares, como un seguro de
ahorro. Si la cuenta solo acepta otra moneda (su línea dice
`open Assets:Seguro USD`), después de Cuenta aparece "Monto en USD". Escribe
cuántos dólares fueron. La app pone los pesos del movimiento:

```beancount
2026-11-23 * "Seguro de ahorro"
  Assets:Banco   -7,026.22 MXN
  Assets:Seguro     366.15 USD @@ 7,026.22 MXN
```

- Sin ese monto, la app no guarda, y la fila dice qué falta.
- Los decimales van con punto: `366.15`, no `366,15`.
- El monto cambia cada vez, así que "Siempre" no aparece en esa fila.
- La pestaña Campos de una transacción también tiene el campo.
- No aparece en las cuentas de inversión que llevan lotes (su `open` termina en
  `"FIFO"`). Esas se escriben en el texto, con su costo.

### Escribir una categoría

Cuenta acepta el nombre completo o una parte, con o sin acentos:

| Escribes | La app usa |
|---|---|
| `super` | `Expenses:Súper` |
| `luz` | `Expenses:Luz-agua-y-gas` |
| `coffee` | `Expenses:Food:Coffee` |
| `veterinario`, y no existe | El botón "Crear Expenses:Veterinario y guardar" |

- Escribe palabras completas, desde la primera: `vet` no encuentra
  `Veterinario`, y `gas` no encuentra `Luz-agua-y-gas`.
- Si varias cuentas coinciden, la fila dice cuáles y no se guarda nada.
- Una cuenta de banco, una tarjeta o una de `Equity` siempre lleva su nombre
  completo.
- Una categoría nueva es un gasto si el dinero sale y un ingreso si entra. Para
  otra cosa, como un reembolso, escribe el nombre completo.

### Una cuenta que no existe

Si escribes una cuenta que el ledger no tiene, la fila dice que no
existe y muestra el botón "Crear" con su nombre. El botón abre esa cuenta y guarda todo el formulario, en un solo commit.

- Una categoría (`Expenses` o `Income`) se abre el `2000-01-01`, para que también
  la uses en un estado de cuenta más viejo.
- El `open` de otra cuenta lleva la fecha del primer día del mes del primer
  movimiento que la usa. Si ese movimiento es del día 1, lleva el primer día del mes
  anterior.
- El `open` va en `account_opens.beancount` si el ledger lo tiene. Si no, va
  en el archivo principal.
- Cada botón abre una sola cuenta, la que nombra su fila. Con dos cuentas
  nuevas, presiona el botón de cada una: después del primero, su fila dice
  "se crea al guardar" y nada se guarda todavía. El segundo abre las dos y
  guarda.
- Una cuenta cerrada, o un nombre que Beancount no acepta (como
  `expenses:comida`), no tiene botón. Corrige la cuenta.

El formulario de una transacción (la pestaña Campos, que se abre con la fecha
del movimiento) tiene el mismo botón.

### Cuentas sugeridas

Al terminar cada corrida, la app pide al modelo tres cuentas para cada
movimiento sin clasificar. El modelo ve los cinco movimientos pasados del
ledger que más se parecen y la cuenta que elegiste para cada uno. Revisar
llena la cuenta con la primera y muestra las otras dos abajo, en "Otras". Si
presionas una, pasa al campo. Guardar guarda lo
que dicen los campos: una sugerida que no cambias se guarda igual que una que
escribes.

- Un movimiento que una regla toca pero sin `account`, como Amazon, no tiene
  sugerencia, porque lo revisas en otro lado.
- En las pruebas con los estados de cuenta de 2026, la primera sugerida fue
  la correcta en 64 % de los movimientos, y una de las tres en 78 %. Un estado
  de cuenta de 36 movimientos cuesta cerca de 0.01 USD, y cuenta en el límite
  del mes.
- Si un estado de cuenta no tiene sugerencias, porque se procesó antes o
  porque falló la llamada, Revisar muestra "Sugerir cuentas". El botón crea
  una corrida, y al terminar la corrida lleva de vuelta a Revisar.

## Hacer una regla desde un movimiento

1. Abre el estado de cuenta.
2. En un movimiento sin clasificar, presiona "Hacer regla".
3. Llena `payee`, `narration` y `account`.
4. Si la descripción trae datos que cambian, como una fecha o un folio, acorta
   el patrón.
5. Presiona "Guardar". La app abre Revisar.
6. Presiona "Aplicar reglas".

"Hacer regla" agrega una entrada al final de `start_with`, con la descripción
como patrón. El cursor queda después de `account:`. El resto del archivo no
cambia, con sus comentarios y su orden. Si el patrón ya existe, el editor abre
el archivo sin cambios. Un campo vacío no cambia nada: un `payee` vacío deja
el de la transacción. Al guardar, la app vuelve a Revisar el estado de cuenta.

## Clasificar un movimiento sin regla

Un movimiento que no se repite no necesita una regla.

1. En la vista Ver del estado de cuenta, presiona la fecha del
   movimiento.
2. En el editor, cambia `Expenses:FIXME` por la cuenta.
3. Presiona "Guardar".

Antes de guardar, la app revisa el ledger. Si el cambio agrega errores, la app
no lo guarda y marca las líneas con error. Si no, guarda el archivo y hace
commit.
