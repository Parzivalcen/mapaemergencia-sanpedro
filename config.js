// ============================================================
//  CONFIGURACIÓN — es el único archivo que tenés que editar
// ============================================================
//
//  Mientras SUPABASE_URL esté vacío, la app funciona en MODO PRUEBA:
//  los reportes se guardan solo en tu navegador y nadie más los ve.
//
//  Para activarla de verdad: pegá acá los datos de tu proyecto de Supabase
//  (Project Settings → API) y volvé a subir la carpeta.

window.CONFIG = {
  // TODO: pegar acá la URL y la clave "anon public" de TU proyecto de Supabase
  // (Project Settings → API). Mientras estén vacías, la app funciona en MODO PRUEBA:
  // los reportes se guardan solo en el navegador y nadie más los ve.
  SUPABASE_URL: "https://uuaejhozfjglrxdgqead.supabase.co",
  // clave "anon public" (es pública por diseño; la seguridad está en las reglas de sql/instalar.sql)
  SUPABASE_ANON_KEY: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InV1YWVqaG96ZmpnbHJ4ZGdxZWFkIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTcxOTMyMjgsImV4cCI6MjExMjc2OTIyOH0.nX6IncSz-uKulJy1oECS9dU4oKEK2H4aobt1z0_ovcU",

  // Aviso manual arriba del mapa (dejá "" para no mostrar nada). Ej: "ANDE informa: 60% repuesto en zona sur"
  AVISO: "",

  // Modo liviano: en vez del canal "en vivo" de Supabase (pesado con miles de personas),
  // cada navegador pide solo los reportes nuevos cada POLL_SEGUNDOS. Recomendado con mucho tráfico.
  TIEMPO_REAL: false,
  POLL_SEGUNDOS: 90,

  // Mínimo de reportes para pintar un barrio (con menos queda en gris).
  // Con 1, un solo vecino podía pintar el barrio entero de rojo. Con 2 hacen falta
  // dos vecinos distintos; para una ciudad con poco movimiento todavía es alcanzable.
  // Cuando haya más participación, se puede subir a 3 (el valor del proyecto original).
  MIN_REPORTES: 2,

  // Margen alrededor de los barrios donde todavía se puede reportar (en metros).
  // Un punto en ese margen se asigna al barrio más cercano.
  MARGEN_REPORTE_M: 500,

  // Pregunta opcional "¿Hay un árbol caído en tu cuadra?" en el reporte
  PREGUNTA_ARBOL: true,
  // Foto opcional del árbol
  FOTOS_ARBOL: true,
  // "¿Dónde está el árbol?": en mi cuadra / en otro lugar
  UBICACION_ARBOL: true,
  // contador anónimo de visitas
  CONTAR_VISITAS: true,

  // Puntos de ayuda (locales con internet, carga, agua…). false = oculto
  PUNTOS_AYUDA: true,

  // Pedidos de asistencia (ayuda en emergencia por lluvia o inundación). false = oculta la función.
  ASISTENCIA: true,
  // Opciones para pedir ayuda. "Otros" se agrega solo, con su caja de texto.
  ASISTENCIA_CATS: [
    "Agua potable",
    "Alimentos",
    "Abrigo / dónde dormir",
    "Frazadas y ropa",
    "Medicamentos",
    "Atención médica",
    "Traslado / rescate",
    "Limpieza de lodo",
    "Electricidad / generador",
    "Animales y mascotas",
    "Carga de celular"
  ],
  // Semáforo de pedidos: cuántos pedidos abiertos en un barrio lo pintan de rojo o amarillo.
  ASISTENCIA_NIVEL: { rojo: 5, amarillo: 2 },
  // Color de cada pedido puntual en el mapa, distinto de los puntos de reporte (luz/agua/señal).
  ASISTENCIA_COLOR: "#7c3aed",

  // Operadoras que se pueden elegir
  OPERADORAS: ["Tigo", "Personal", "Claro"],
  // Colores de cada operadora (solo identidad; la calidad de señal usa el semáforo)
  OPERADORA_COLOR: { Tigo: "#0033a0", Personal: "#00b9ee", Claro: "#da291c" },

  // Texto que se comparte por WhatsApp
  // Link oficial del sitio (el que se comparte) y repositorio público del código
  SITIO_URL: "https://parzivalcen.github.io/mapaemergencia-sanpedro/",
  REPO_URL: "https://github.com/Parzivalcen/mapaemergencia-sanpedro",
  // Agradecimiento que se muestra en Info (el detalle está en CHANGELOG.md)
  GRACIAS: "Gracias a Guido Boselli y a quienes colaboraron en el mapa original del Gran Asunción, y a los vecinos de San Pedro de Ycuamandyyú que reportan.",
  // Novedades: en Info se muestran las 2 primeras (texto); en el Resumen, la primera en una línea (titulo).
  NOVEDADES: [
    { fecha: "13/12", titulo: "Arranca el mapa de San Pedro", texto: "Este mapa se armó para San Pedro de Ycuamandyyú, con los barrios del casco urbano, las localidades ribereñas y la zona del ex aeropuerto. Sumamos los pedidos de asistencia para que los albergues y quienes ayudan sepan quién necesita qué." }
  ],

  TEXTO_COMPARTIR: "Reportá si tenés luz, agua y señal en tu barrio, y actualizá cuando te vuelva: así el barrio se pinta de verde. Mapa colaborativo de San Pedro de Ycuamandyyú (iniciativa ciudadana):",
  // para pedir a vecinos que actualicen (Resumen → Buenas noticias)
  TEXTO_ACTUALIZAR: "¿Te volvió la luz? Entrá al mapa de emergencia y actualizá tu reporte: así tu barrio se pinta de verde y se ve dónde todavía falta.",

  // WhatsApp para árboles caídos (botón en Info: marcás el lugar y abre WhatsApp con la ubicación).
  // Vacío = el botón no se muestra. Pendiente: el número de la Municipalidad de San Pedro.
  ARBOLES_WA: "",

  // Info útil — editá libremente. tel: número para llamar · wa: número de WhatsApp · url: enlace
  // Números de la Municipalidad confirmados como oficiales el 11/12/2026. Revisá y actualizá a medida que las autoridades informen.
  INFO: [
    { titulo: "Emergencias", items: [
      { nombre: "Emergencias (policía, bomberos, ambulancia)", tel: "911" },
      { nombre: "Bomberos Voluntarios", tel: "132" }
    ]},
    // Números que la Municipalidad dispone para emergencias (no son la línea
    // de atención ciudadana del municipio). Para sumar WhatsApp, cambiar tel por wa
    // y usar el formato internacional: 595 + número sin el 0 inicial.
    { titulo: "Emergencias — Municipalidad", items: [
      { nombre: "Emergencias municipales", tel: "0971847978", detalle: "Número dispuesto por la Municipalidad" },
      { nombre: "Emergencias municipales (alternativo)", tel: "0972883472", detalle: "Si el primero no responde" }
    ]},
    { titulo: "Luz — ANDE", items: [
      { nombre: "Reclamo por falta de energía", tel: "160", detalle: "Opción 1" },
      { nombre: "WhatsApp de ANDE (asistente «Luz»)", wa: "595962160160", detalle: "0962 160 160 · reclamos sin llamar" },
      { nombre: "Cables caídos", detalle: "No te acerques ni los toques. Llamá al 160." }
    ]},
    // TODO: pegar el WhatsApp de la Junta de Saneamiento cuando lo tengas.
    // Va en formato internacional, sin "+" ni espacios ni guiones (ej: 595981123456).
    // Mientras esté vacío se muestra el texto pero no hay botón para abrir WhatsApp.
    { titulo: "Agua — Junta de Saneamiento", items: [
      { nombre: "WhatsApp de la Junta de Saneamiento", wa: "", detalle: "Número a confirmar" }
    ]}
  ]
};
