# Dineritos

Dineritos es una app web para la contabilidad personal. Convierte los estados
de cuenta en PDF de bancos, tarjetas y casas de bolsa en archivos de Beancount.

Así funciona:

1. Subes uno o más PDF, desde la página o desde un atajo de iOS.
2. La app identifica la cuenta y el periodo, y tú los confirmas en Subidas.
   El último estado de cuenta de una cuenta no necesita tu confirmación.
3. Una corrida en segundo plano extrae las transacciones con un modelo de
   OpenAI o de Anthropic.
4. La corrida aplica las reglas de la cuenta y escribe un archivo `.beancount`.
5. La corrida incluye el archivo en el ledger y hace commit y push.

El ledger es un repo de git con un layout fijo. `bin/new-ledger` crea uno
vacío. Los PDF viven en un bucket compatible con S3, o en disco si no
configuras uno.

## Las secciones de la app

El menú va a la izquierda: Dashboard; en Finanzas, Estado de resultados, Balance
general, Diario y Facturas; en Documentos, Cuentas, Subidas y Archivos; y al
final, Configuración y Salir. En una ventana angosta, un clic en el nombre lo encoge
hasta dejar una "D", y otro lo abre. En el teléfono, un botón abajo a la derecha
lo abre. Un disco rojo dice cuántas cosas esperan: estados de cuenta que faltan
o que hay que revisar, subidas por confirmar y errores del ledger.

Configuración tiene su propio menú, y "‹ Volver" regresa al último ledger que
abriste. Del ledger: General (el nombre, el RFC y borrarlo), Repositorio (el
archivo principal, el remoto y la copia para descargar) y Conexiones (los
Shortcuts de iOS, los agentes por MCP y las facturas del SAT). De tu cuenta: Mi
cuenta (el nombre, el correo, las llaves de acceso y cerrar las otras sesiones),
Uso del modelo y Ledgers.

**Dashboard** empieza con lo que está pendiente, y cada cosa lleva a donde se
resuelve: un estado de cuenta que falta, que hay que revisar o cuyo saldo no
cuadra, una corrida que falló, un PDF por confirmar, una transferencia sin
pareja, una tarjeta que pagaste y que no has subido o los errores del ledger. Abajo dice tu patrimonio neto de hoy, cuánto
cambió desde que cerró el año pasado y por qué: lo que ganaste, lo que gastaste,
lo que suman los movimientos sin clasificar, las contribuciones a capital y los
retiros, que son lo que pasa por `Equity` (una donación, un saldo inicial), y el resto, que son cambios de precio, el
dólar y otros ajustes. Todo va en pesos, y cada cantidad lleva a su página,
menos el resto. En enero habla del año que acaba de cerrar, y en el primer año
de un ledger dice cuánto te queda. Una línea muestra tu patrimonio neto de los
últimos 12 meses: al apuntar a un mes dice su cantidad, y un clic lo abre en
Balance general.

**Cuentas** muestra el estado de los dos últimos periodos de cada cuenta: listo,
"N por revisar", "saldo no cuadra", falta, falló, o el día en que cierra. "saldo
no cuadra" da la diferencia contra el saldo del PDF (ver
[Los saldos](docs/ledger.md#los-saldos)), y si antes falta un mes, dice cuál. Ahí también están la configuración y
las reglas de cada cuenta, y "Nueva cuenta". El nombre de una cuenta lleva a sus
PDF y a los periodos que faltan; en una cuenta cerrada, solo los anteriores a su
último PDF. **Archivos** tiene los archivos del ledger que
editas aquí.

**Subidas** tiene dos listas. Pendientes son los PDF que esperan o que se están
procesando. Anteriores son los estados de cuenta que ya pasaron por aquí, con lo
que sigue en cada uno. La hora en que terminó una corrida lleva a su salida, y
una corrida fallida puede tener el botón "Reintentar".

El admin invita a cada persona en Usuarios. Le llega un correo con el nombre que
el admin tiene en Mi cuenta. Al entrar la primera vez, la app le crea el ledger
"Mis finanzas" y abre la página para subir sus PDF. Ahí también puede conectar su
propio repo de Beancount, que toma el lugar de "Mis finanzas" si sigue vacío.

Si el ledger no tiene la cuenta de un PDF, la app dice qué banco, qué tipo de
cuenta y qué periodo encontró. Al confirmarla, la da de alta y procesa todos sus
PDF. Así empieza un ledger nuevo, y de ahí sigue la página de tus categorías
(ver [setup.md](docs/setup.md#una-cuenta-nueva)).

Los PDF que subes esperan en Pendientes, el más nuevo arriba. Cada uno dice la
cuenta y el periodo que encontró la app, y Procesar lo procesa. "Corregir" abre
el PDF junto a la cuenta y el periodo, para cambiarlos. Si ese estado de cuenta
ya existe, el botón dice "Sobrescribir". En la misma hoja, "Guardar solo el
PDF" guarda el archivo y no extrae nada. Si el PDF es el estado de cuenta que la cuenta espera, la app lo
procesa sola (ver [setup.md](docs/setup.md#sin-confirmar)). Al
terminar, pasa a Anteriores y dice qué sigue, por ejemplo cuántos movimientos
hay por revisar.

Desde el iPhone, un atajo de iOS manda los PDF a Subidas desde la hoja de
compartir (ver [setup.md](docs/setup.md#subir-desde-el-iphone)).

Cada estado de cuenta tiene su página, con tres vistas: Ver, Editar y el PDF.
Ver y el Diario muestran cada movimiento con el payee, la narración y su
monto. Un monto negativo es dinero que sale, y uno positivo es dinero que
entra. En el Diario, las cuentas están adentro del renglón, cada una con su
monto. En Ver están a la vista, sin la cuenta del estado, y solo un movimiento
dividido dice el monto de cada cuenta. Si una regla o una edición cambió la
narración, el renglón guarda la descripción del banco: en Ver tiene un ▸, y un
clic la muestra. En el Diario queda abajo de las cuentas.
En Ver y en el Diario, la fecha de un movimiento abre esa transacción: su
payee, su narración y sus cuentas, con la lista de los payees del ledger y la
de las cuentas abiertas. Si cambias la narración, la original queda en
`source_desc`. Una transacción puede decir qué factura la explica, con una
línea `cfdi: "<uuid>"` bajo su encabezado: la página de esa factura liga
entonces a cada transacción que la nombra, y el renglón de la transacción, en
Ver y en el Diario, liga a la factura. Revisar escribe esa línea, la página
de la factura también, y la puedes escribir a mano. Editar abre el texto Beancount en el editor, para la fecha, los
montos o una división.
"Hacer regla" crea una regla desde un movimiento. Mientras queda algo sin
clasificar, el botón amarillo "Revisar" dice cuántos movimientos faltan y abre
Revisar: los movimientos sin clasificar en un solo formulario, con su cuenta,
su payee y su narración. El modelo sugiere tres
cuentas para cada uno, a partir de los movimientos que ya clasificaste, y la
primera ya está en el campo. Si entre tus facturas hay una del mismo monto,
a no más de tres días del cargo, el movimiento la muestra con lo que dice que
compraste, y el modelo sugiere la cuenta por eso: así un cargo de Amazon ya
dice qué fue. Con la casilla "Factura" marcada, guardar liga el movimiento
con su factura. "Guardar" los guarda todos en un solo commit.

Cada cambio que guardas es un commit y un push, que tarda unos segundos. Para
hacer varios seguidos, el Diario y Ver tienen el botón "Varios cambios": el
ícono de una lista con un +. Mientras está prendido, una barra arriba de cada
página cuenta los cambios pendientes: cada uno se escribe y se valida al
guardarlo, y la app ya lo muestra, pero no sube.
"Guardar todo" los sube en un solo commit, aunque estén en varios archivos.
"Descartar" los quita todos. Si una corrida empieza o das "Actualizar" antes
de guardar, los pendientes quedan en un commit propio, que sube con "Guardar
todo".

El Resumen de **Balance general** muestra lo que tienes y lo que debes, mes por
mes, en pesos: una barra por mes con tus bienes, inversiones y efectivo, y las
deudas abajo de cero. Se ven 12 meses. Las flechas llevan a los anteriores, y el
menú sobre el total lleva a cualquier mes. La casilla
"Bienes" los quita de la gráfica, de la lista y del total. Al señalar un mes, la
gráfica da el neto y la lista de abajo da sus montos. Cada franja se abre para
ver qué tiene adentro, hasta llegar al Diario de una cuenta.
[ledger.md](docs/ledger.md#los-grupos-de-balance-general) dice en qué grupo cae cada
cuenta.

**Finanzas** tiene los reportes: Estado de resultados, Balance general y
Diario. Los dos primeros abren en su Resumen, una gráfica en pesos, y tienen al
lado su Tabla, por año, trimestre o mes, en MXN o por moneda. El Resumen de
Estado de resultados muestra de dónde vino el dinero y a dónde se fue; no cabe
en un teléfono, que muestra la tabla. De una tabla, el menú lleva a la tabla
del otro reporte, y el periodo se conserva.
Cada cifra lleva al Diario, que lista los movimientos detrás de ella. En una
cuenta de activo, pasivo o capital, el Diario también da el saldo después de
cada movimiento.

Si el ledger tiene errores, el menú tiene además "Errores", con el número, que
lleva a la página de errores.

Claude puede leer el ledger y contestar preguntas sobre tu dinero, por ejemplo
en qué se fue el mes (ver [setup.md](docs/setup.md#preguntarle-a-claude)).

**Facturas** guarda tus CFDI: las facturas que emitiste y recibiste, tus
recibos de nómina y tus constancias de retenciones. `bin/cfdi` los baja del
SAT con tu e.firma, que nunca sale de tu computadora, y los sube a la app (ver
[setup.md](docs/setup.md#bajar-tus-facturas-del-sat)). Tiene tres páginas:

- Año fiscal: lo que dicen los documentos de un año, para tu declaración
  anual. Arriba van las cifras del año: ingresos, impuestos retenidos,
  deducciones de nómina, el neto que te llegó y tus deducciones personales.
  Abajo, sueldos por patrón (gravado, exento, ISR retenido, IMSS), intereses y
  otras retenciones por emisor, las facturas que emitiste por cliente, tus
  deducciones personales por concepto, con lo que pagaste en efectivo, y al
  final el resto de las facturas que recibiste por emisor, que no entran en
  las cifras. Cada tabla aparece solo si ese año tiene documentos de ese
  tipo, y una tabla larga muestra sus 10 renglones mayores y suma el resto en
  "Otros", que abre todos. La página no calcula el impuesto.
- CFDIs: los documentos del año, con filtros y el XML de cada uno. La
  búsqueda lee el nombre, el RFC, el folio fiscal y lo que dicen los
  conceptos, y avisa si otros años tienen resultados. Cada renglón dice lo
  primero que se compró, y "en el ledger" si una transacción lo nombra.
  "Sin ligar" deja solo los que ninguna transacción nombra. Un renglón de Año
  fiscal abre los documentos de ese emisor o cliente, con su nombre como
  título y su total al final.
  Cada documento abre su página. Arriba dice de quién es, qué es, su total,
  si está en el ledger y con qué transacciones, cómo se pagó, y si es una
  deducción personal (una pagada en efectivo lleva un aviso). Luego, lo que
  dice: los conceptos con sus precios y los impuestos, el recibo de nómina
  con sus percepciones y deducciones hasta el neto, los pagos con las
  facturas que cubren, o la constancia de retenciones. "Datos fiscales"
  guarda el resto: las dos partes completas, el folio fiscal y el timbre.
  Su regreso lleva a la lista de donde vienes, con sus filtros, y sus
  flechas al documento anterior y al siguiente de esa lista.
  Bajo el título, "Ligar a una transacción" muestra las transacciones del
  ledger que el documento puede explicar: las del mismo monto hasta 35 días
  de su fecha, y las de hasta 20 % más (una propina) hasta 10 días. Marcas
  una o varias y "Ligar" escribe la factura en cada una, en un solo commit.
  Si ninguna es, buscas por payee o narración. "Quitar" deshace una liga.
  "Imprimir" abre la representación impresa del documento, en una hoja
  tamaño carta que el navegador imprime o guarda como PDF: todo lo que dice,
  el importe con letra, los certificados, los sellos, la cadena original del
  timbre y el código QR que lleva a la verificación del SAT. La constancia
  de retenciones sale sin código QR.
- Por ligar: los documentos del año que tienen una sola transacción con su
  monto, a tres días o menos: las facturas que recibiste con su cargo y los
  recibos de nómina con su depósito. Cada par viene marcado. Quitas la marca
  de los que no son, y "Ligar los marcados" escribe todos en un solo commit.
  Abajo dice cuántos documentos del año siguen sin ligar. Esos se ligan
  desde la página de cada uno. Una factura de pago diferido (PPD) se liga por
  su recibo de pago, con el día y el monto del pago, hasta diez días. Si una
  transacción ya nombra la factura, "Ligas que pasan a su recibo de pago" la
  cambia por el recibo.

Una factura de pago diferido no dice cómo se pagó: lo dice su recibo de pago.
Por eso la transacción del ledger nombra el recibo, y la factura queda "en el
ledger" por él. La página de la factura tiene una tabla "Pagos" con cada pago:
su fecha, su forma, lo pagado, el saldo y su transacción. En las listas, un
recibo de pago muestra lo que pagó.

## Documentación

- [Instalar, correr y desplegar](docs/setup.md)
- [El ledger: el repo, las cuentas y los prompts](docs/ledger.md)
- [Las reglas: cómo clasificar las transacciones](docs/rules.md)

## Desarrollo

```bash
bin/test        # rake test y rubocop
```

La versión 2.0.0 reemplazó la herramienta de línea de comandos con esta app.

## Licencia

MIT
