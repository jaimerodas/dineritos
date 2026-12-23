# frozen_string_literal: true

module Dineritos
  # The SAT's catalogs that the page of a document names: a code => its name. A code that a
  # catalog lacks shows as it is.
  module CfdiCatalogs
    # c_FormaPago
    FORMS = {
      '01' => 'Efectivo', '02' => 'Cheque nominativo', '03' => 'Transferencia electrónica de fondos',
      '04' => 'Tarjeta de crédito', '05' => 'Monedero electrónico', '06' => 'Dinero electrónico',
      '08' => 'Vales de despensa', '12' => 'Dación en pago', '13' => 'Pago por subrogación',
      '14' => 'Pago por consignación', '15' => 'Condonación', '17' => 'Compensación', '23' => 'Novación',
      '24' => 'Confusión', '25' => 'Remisión de deuda', '26' => 'Prescripción o caducidad',
      '27' => 'A satisfacción del acreedor', '28' => 'Tarjeta de débito', '29' => 'Tarjeta de servicios',
      '30' => 'Aplicación de anticipos', '31' => 'Intermediario pagos', '99' => 'Por definir'
    }.freeze
    # c_MetodoPago
    METHODS = { 'PUE' => 'Pago en una sola exhibición', 'PPD' => 'Pago en parcialidades o diferido' }.freeze
    # c_UsoCFDI. D01 to D10 are the personal deductions.
    USES = {
      'G01' => 'Adquisición de mercancías', 'G02' => 'Devoluciones, descuentos o bonificaciones',
      'G03' => 'Gastos en general', 'I01' => 'Construcciones', 'I02' => 'Mobiliario y equipo de oficina',
      'I03' => 'Equipo de transporte', 'I04' => 'Equipo de cómputo y accesorios',
      'I05' => 'Dados, troqueles, moldes, matrices y herramental', 'I06' => 'Comunicaciones telefónicas',
      'I07' => 'Comunicaciones satelitales', 'I08' => 'Otra maquinaria y equipo',
      'D01' => 'Honorarios médicos, dentales y hospitalarios', 'D02' => 'Gastos médicos por incapacidad o discapacidad',
      'D03' => 'Gastos funerales', 'D04' => 'Donativos', 'D05' => 'Intereses reales de créditos hipotecarios',
      'D06' => 'Aportaciones voluntarias al SAR', 'D07' => 'Primas de seguros de gastos médicos',
      'D08' => 'Transporte escolar obligatorio', 'D09' => 'Depósitos para el ahorro y planes de pensiones',
      'D10' => 'Colegiaturas', 'S01' => 'Sin efectos fiscales', 'CP01' => 'Pagos', 'CN01' => 'Nómina',
      'P01' => 'Por definir'
    }.freeze
    # c_RegimenFiscal
    REGIMES = {
      '601' => 'General de Ley Personas Morales', '603' => 'Personas Morales con Fines no Lucrativos',
      '605' => 'Sueldos y Salarios e Ingresos Asimilados a Salarios', '606' => 'Arrendamiento',
      '607' => 'Enajenación o Adquisición de Bienes', '608' => 'Demás ingresos',
      '610' => 'Residentes en el Extranjero sin Establecimiento Permanente en México',
      '611' => 'Ingresos por Dividendos', '612' => 'Personas Físicas con Actividades Empresariales y Profesionales',
      '614' => 'Ingresos por intereses', '615' => 'Ingresos por obtención de premios',
      '616' => 'Sin obligaciones fiscales', '620' => 'Sociedades Cooperativas de Producción',
      '621' => 'Incorporación Fiscal', '622' => 'Actividades Agrícolas, Ganaderas, Silvícolas y Pesqueras',
      '623' => 'Opcional para Grupos de Sociedades', '624' => 'Coordinados',
      '625' => 'Actividades Empresariales a través de Plataformas Tecnológicas',
      '626' => 'Régimen Simplificado de Confianza'
    }.freeze
    # c_Impuesto. A retención 1.0 says the code with two digits.
    TAXES = { '001' => 'ISR', '002' => 'IVA', '003' => 'IEPS', '01' => 'ISR', '02' => 'IVA', '03' => 'IEPS' }.freeze
    # c_TipoRelacion
    RELATIONS = {
      '01' => 'Nota de crédito de estos documentos', '02' => 'Nota de débito de estos documentos',
      '03' => 'Devolución de mercancía de estos documentos', '04' => 'Sustituye a estos documentos',
      '05' => 'Traslado de mercancías facturadas en estos documentos',
      '06' => 'Factura de estos traslados', '07' => 'Aplica el anticipo de estos documentos'
    }.freeze
    # The catalog of a value, by the label that the page gives it.
    BY_LABEL = { 'Forma de pago' => FORMS, 'Método de pago' => METHODS, 'Uso' => USES, 'Régimen fiscal' => REGIMES,
                 'Impuesto' => TAXES }.freeze
    # The blocks of a complement and their attributes that the page names in Spanish. Any
    # other shows with the name that the XML gives it.
    LABELS = {
      'SistFinanciero' => 'Del sistema financiero',
      'RetiroAORESRetInt' => 'Retiro en el periodo', 'OperFinancDerivad' => 'De operaciones financieras derivadas',
      'MontIntNominal' => 'Interés nominal', 'MontIntReal' => 'Interés real', 'Perdida' => 'Pérdida',
      'CveTipDivOUtil' => 'Tipo de dividendo',
      'MontISRAcredRetMexico' => 'ISR acreditable retenido en México',
      'MontISRAcredRetExtranjero' => 'ISR acreditable retenido en el extranjero',
      'MontRetExtDivExt' => 'Retención en el extranjero', 'TipoSocDistrDiv' => 'Tipo de sociedad',
      'MontISRAcredNal' => 'ISR acreditable nacional', 'MontDivAcumNal' => 'Dividendo acumulable nacional',
      'MontDivAcumExt' => 'Dividendo acumulable extranjero', 'EnajenaciondeAcciones' => 'Enajenación de acciones',
      'ContratoIntermediacion' => 'Contrato de intermediación',
      'Donatarias' => 'Donataria', 'noAutorizacion' => 'Número de autorización',
      'fechaAutorizacion' => 'Fecha de autorización', 'leyenda' => 'Leyenda',
      'ImpuestosLocales' => 'Impuestos locales', 'Arrendamientoenfideicomiso' => 'Arrendamiento en fideicomiso'
    }.freeze
  end
end
