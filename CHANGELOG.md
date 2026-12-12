# Actualizaciones

Cambios del mapa, de lo más nuevo a lo más viejo.

## Gracias

Este mapa también se hizo con ideas de la comunidad. Varias propuestas llegaron por GitHub antes o al mismo tiempo que las hacíamos, y terminaron formando parte del mapa. Gracias a:

- [@curcov](https://github.com/curcov): el análisis del límite de conexiones en vivo de Supabase y la propuesta de pedir solo los reportes nuevos en vez de recargar todo, con un mensaje de estado que no se lea como "no tenés internet". Es el "modo liviano" que sostuvo el mapa con miles de vecinos conectados. También la solución para que el recuadro del barrio no se cierre solo, incorporada tal cual (#1), y la idea de sumar el Gran Asunción, que llegó en la v2.0 (#2).
- [@oscarnortiz](https://github.com/oscarnortiz): las ideas de marcar árboles caídos con su ubicación exacta y de prender y apagar capas del mapa, y de que los vecinos confirmen si un árbol "sigue ahí" o "ya lo levantaron". Las tres hoy están en el mapa (#4, #5, #6).
- [@juanpa27](https://github.com/juanpa27): la idea de sumar ciudades vecinas, empezando por Lambaré, y de ver los datos por ciudad, que llegó con el Gran Asunción (#3).
- [@gomezag](https://github.com/gomezag): la idea de ver los reportes hora por hora, que hoy está en el panel técnico y en el gráfico por hora de "Buenas noticias" (#7).
- [@mkipp77-lab](https://github.com/mkipp77-lab): las ideas de recuperar un reporte que no se pudo enviar y de avisar con claridad en qué estado quedó cada envío (#8), y de destacar en el semáforo la información más reciente (#10). Las dos hoy están en el mapa.

Y gracias a los miles de vecinos que reportaron y compartieron el link.

## v2.1.2 · 13/12/2026
- Informe en vivo: debajo de "actualizaciones" se muestra cuántas fueron cambios de estado reales (volvió o se cortó la luz, el agua o la señal), para distinguirlas de los "sigo igual".
- El aviso "¿Cambió algo?" al volver a entrar aparece si tu último reporte tiene más de 1 hora (antes, 10 minutos), justo cuando deja de contar como reciente en el semáforo.

## v2.1.1 · 12/12/2026
- Fotos de árboles sin señal: la foto queda guardada en el teléfono junto con el reporte y se sube sola cuando vuelve la señal. Antes, el reporte se guardaba pero la foto se perdía.
- Leyenda del mapa compacta: los colores en una fila y la intensidad debajo. Ocupa menos de un tercio que antes. La explicación completa de los colores pasó a Info.

## v2.1 · 12/12/2026
- Árboles: al tocar un árbol en el mapa, cualquier vecino puede marcar "Sigue ahí" o "Ya lo levantaron" (idea de @oscarnortiz, #6). Un árbol cuenta como confirmado con 2 reportes, o con 1 reporte + 1 "sigue ahí". Cuando 2 vecinos dicen que ya lo levantaron, se muestra con ✓ durante 24 h y sale del conteo. Las mismas reglas valen en el mapa, el Resumen, el informe y los contadores.
- Los árboles levantados también suman en "Buenas noticias" y en el informe en vivo.
- Semáforo: el color de cada barrio es más fuerte cuanto más reciente es su último reporte (última hora, de 1 a 3 h, más de 3 h), explicado en la leyenda. No cambia ningún porcentaje (idea de @mkipp77-lab, #10).
- Envíos: si el servidor rechaza un reporte que estaba en espera, ya no se pierde. Aparece "Revisar y reintentar" con las respuestas y el comentario cargados. Los avisos distinguen enviado, pendiente y guardado sin conexión, y avisan si el teléfono no pudo guardarlo (idea de @mkipp77-lab, #8).
- Antiabuso: cada celular puede marcar un mismo árbol una vez cada 6 h, y como mucho 10 árboles por minuto.
- Base de datos: `sql/instalar.sql` incluye la tabla `arboles_votos`.
- Cómo aportar: [CONTRIBUTING.md](CONTRIBUTING.md). El código se revisa cada 12 o 24 horas, y por ahora la prioridad son las optimizaciones antes que las funciones nuevas.

## v2.0 · 12/12/2026
Primeras 24 horas después del lanzamiento. El repositorio pasa a mostrar el estado actual: la base completa está en `sql/instalar.sql` y las consultas en `sql/consultas/`. Los parches anteriores quedan en el historial.

- El recuadro de un barrio ya no se cierra solo cuando llegan reportes nuevos: se actualiza (solución de @curcov, PR #1).
- **Buenas noticias:** el Resumen muestra en verde cuántos hogares recuperaron la luz y el agua, cuántos árboles se levantaron y los barrios que más mejoran. El informe suma la sección "Progreso" (24 h) con un gráfico por hora.
- **Informe en vivo:** sección "Por ciudad" y rankings de barrios que incluyen el Gran Asunción. Los reportes que se habían guardado sin barrio quedaron ubicados en el suyo.
- Info: sin novedades (están en el Resumen) y con links al informe en vivo y al panel técnico.
- **Panel técnico** (`/panel.html`): uso del sitio y datos técnicos, separados del informe en vivo. El informe público queda enfocado en la situación de los vecinos.
- Resumen: una línea con el % sin señal de cada operadora.
- **Informe en vivo:** señal por operadora (Tigo, Personal, Claro): qué parte de cada una tiene señal buena, va y viene o no tiene.
- **Resumen renovado, más simple:** el período elegido se ve y se cambia desde ahí, gráficos de luz, agua y señal, cifras por ciudad con barras (al tocar una, el mapa va a esa ciudad), los 5 barrios más críticos y un buscador para encontrar el tuyo. Las descargas quedan plegadas al final. La evolución, las operadoras y el detalle de árboles quedaron en el informe en vivo.
- Info: se sacaron los links automáticos que algunos celulares agregaban a los nombres de ciudades.
- **Gran Asunción:** más de 4 de cada 10 reportes llegaban de fuera de Asunción, así que se sumaron 221 barrios de 9 ciudades (Lambaré, Fernando de la Mora, Villa Elisa, Luque, San Lorenzo, Ñemby, Mariano Roque Alonso, San Antonio y Capiatá), con los límites de cada ciudad. Los reportes que ya se habían hecho en esas zonas se ubican solos en su barrio.
- **Árboles caídos:** en todo el sitio se cuentan los puntos confirmados por 2 o más vecinos. Los reportes sin depurar quedan como dato secundario.
- **Más liviano:** el mapa carga y se actualiza más rápido, y le pide mucho menos a la base de datos.
- El botón "Barrios" pasó a llamarse "Resumen". Las actualizaciones de estado se cuentan aparte de los vecinos.

## v1.x · 11/12/2026
- **Informe en vivo** (`/informe.html`): cifras, evolución por hora, rankings de barrios y uso del sitio. Se actualiza solo cada 5 minutos.
- **Capas:** Barrios, Puntos, Árboles y Ayuda se prenden y apagan por separado.
- **Árboles caídos:** nivel de urgencia, foto opcional y ubicación propia del árbol (en tu cuadra o en otro lugar).
- **Aviso al volver:** si ya reportaste, el mapa te pregunta si cambió algo.
- Período por defecto: últimas 2 horas.

## Diciembre 2026
- Lanzamiento: reportes de luz, agua y señal por barrio de Asunción, semáforo por barrio, datos abiertos y código abierto.
