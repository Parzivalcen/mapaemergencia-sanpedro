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
  SUPABASE_URL: "https://whllvpsufbhwyethggkf.supabase.co",
  // clave "anon public" (es pública por diseño; la seguridad está en las reglas de sql/instalar.sql)
  SUPABASE_ANON_KEY: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6IndobGx2cHN1ZmJod3lldGhnZ2tmIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY5OTAxMjUsImV4cCI6MjExMjU2NjEyNX0.1OMxtvzHwoYBLfFUZHIa-kqmTCVZCHOM_3rXXBUKZ7Y",

  // Aviso manual arriba del mapa (dejá "" para no mostrar nada). Ej: "ANDE informa: 60% repuesto en zona sur"
  AVISO: "",

  // Modo liviano: en vez del canal "en vivo" de Supabase (pesado con miles de personas),
  // cada navegador pide solo los reportes nuevos cada POLL_SEGUNDOS. Recomendado con mucho tráfico.
  TIEMPO_REAL: false,
  POLL_SEGUNDOS: 90,

  // Mínimo de reportes para pintar un barrio (con menos queda en gris)
  MIN_REPORTES: 3,

  // Margen alrededor de los barrios donde todavía se puede reportar (en metros).
  // Un punto en ese margen se asigna al barrio más cercano.
  MARGEN_REPORTE_M: 500,

  // Inicio del corte general (para "¿desde cuándo estás sin luz?" y el contador)
  CORTE_INICIO: "2026-12-08T21:00:00-03:00",
  CORTE_ETIQUETA: "el martes 21 h",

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
  SITIO_URL: "https://mapaemergencia.org",
  REPO_URL: "https://github.com/guidoboselli/mapaemergencia",
  // Agradecimiento que se muestra en Info (el detalle está en CHANGELOG.md)
  GRACIAS: "Gracias a @curcov, @oscarnortiz, @juanpa27, @gomezag, @mkipp77-lab, @mugiwarafx y @marioungui por sus aportes, y a los miles de vecinos que reportaron.",
  // Novedades: en Info se muestran las 2 primeras (texto); en el Resumen, la primera en una línea (titulo).
  // La lista completa está en CHANGELOG.md
  NOVEDADES: [
    { fecha: "12/12", titulo: "Sumamos el área metropolitana", texto: "Sumamos el área metropolitana: más de 4 de cada 10 reportes llegaban de fuera de Asunción. Ya se ven los barrios de Lambaré, Fernando de la Mora, Villa Elisa, Luque, San Lorenzo, Ñemby, Mariano Roque Alonso, San Antonio y Capiatá." },
    { fecha: "12/12", titulo: "Resumen renovado", texto: "Resumen renovado, más simple: el período a la vista, gráficos de luz, agua y señal, cifras por ciudad y los 5 barrios más críticos." }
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
