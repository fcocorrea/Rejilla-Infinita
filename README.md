# RejillaInfinita

Asesor Experto (EA) para MetaTrader 5 que opera una **grilla bidireccional con órdenes stop**. En lugar de predecir hacia dónde irá el precio, el EA coloca órdenes de compra y de venta a distancias regulares y cierra cada operación con una ganancia pequeña y repetible. Trabaja por **ciclos**: cuando el beneficio acumulado alcanza un objetivo porcentual del capital, cierra todo y comienza un ciclo nuevo.

- Versión: 1.00
- Plataforma: MetaTrader 5 (MQL5)
- Archivo: `RejillaInfinita.mq5`

## Advertencia de riesgo

Este EA no coloca Stop Loss fijo en sus operaciones. Si el precio se mueve con fuerza en una sola dirección, las posiciones perdedoras pueden acumularse y consumir margen. Las capas de seguridad reducen ese riesgo, pero no lo eliminan. Pruebe siempre en una cuenta demo y en el Probador de Estrategias antes de usar dinero real. Nada de lo descrito aquí es una garantía de resultados.

## Requisitos

- Cuenta de tipo **Hedging** (cobertura). El EA mantiene compras y ventas abiertas al mismo tiempo sobre el mismo símbolo.
- Trading algorítmico habilitado en el terminal.
- Un gráfico por combinación de símbolo y Magic Number.

## Instalación

1. Copie `RejillaInfinita.mq5` en la carpeta `MQL5\Experts` del terminal (menú Archivo > Abrir carpeta de datos).
2. Abra MetaEditor y compile el archivo con F7.
3. En MetaTrader 5, arrastre el EA desde el Navegador hasta el gráfico deseado.
4. Active "Permitir trading algorítmico" en la pestaña Común y ajuste los parámetros.

## Cómo funciona

### 1. Construcción de la grilla

- **Inicio:** si no hay operaciones ni órdenes, el EA coloca una `Buy Stop` a media distancia por encima del precio Ask y una `Sell Stop` a media distancia por debajo del Bid. Cada una lleva un Take Profit igual a la distancia configurada.
- **Expansión:** en cada tick, si no existe ya una orden o posición del mismo tipo cerca del precio, agrega una nueva `Buy Stop` por encima y una nueva `Sell Stop` por debajo, separadas por la distancia configurada.
- **Distancia dinámica:** si `InpDistance` es 0 o menor, el EA usa el ATR de 14 periodos del gráfico como distancia.

### 2. Control de desequilibrio

Cuando el precio avanza en una dirección, se acumulan más posiciones de un lado que del otro. El EA mide la diferencia entre compras y ventas (activas más pendientes) y actúa en dos niveles:

- **`InpMaxImbalance`:** no se coloca una orden nueva si con ella la diferencia alcanzaría el límite. Si ya lo alcanzó, se eliminan las órdenes pendientes del lado excedido. Un valor de 0 desactiva esta regla.
- **`InpTPImbalance`:** cuando un lado supera al otro por este umbral, el lado minoritario pierde su Take Profit para no cerrarse con ganancia mínima y dejar de servir como cobertura. Un valor de 0 desactiva la regla y todas las posiciones mantienen su Take Profit normal.

### 3. Trailing Stop

Si `InpTrailingStop` es mayor que 0, el EA aplica un Trailing Stop solo a la posición con mayor ganancia flotante. El Stop Loss se activa únicamente cuando la posición ya supera su precio de entrada. Si `InpTPImbalance` está activo, las posiciones del lado minoritario no participan en el trailing.

### 4. Volatility Breaker (interruptor de volatilidad)

Si el indicador elegido (ADX o ATR de 14 periodos) alcanza o supera `InpVolatilityThreshold` y hay posiciones activas, el EA entra en modo defensivo:

- Elimina el Take Profit de todas las posiciones para no cerrarlas prematuramente.
- Cancela órdenes pendientes: todas si compras y ventas activas están igualadas; solo las `Buy Stop` si hay más compras; solo las `Sell Stop` si hay más ventas.
- Solo permite agregar órdenes del lado minoritario y sin Take Profit.
- Suspende la gestión de Take Profit por desequilibrio y el Trailing Stop.

Un umbral de 0 desactiva esta capa. Cuando la volatilidad baja del umbral, el EA reanuda su funcionamiento normal.

### 5. Gestión por ciclos y objetivo de beneficio

- Al iniciar, el EA toma el balance de la cuenta como capital base y calcula el objetivo: `capital base x InpTargetProfitPercent / 100`.
- El beneficio del ciclo suma las operaciones cerradas desde el inicio del ciclo (ganancia, swap y comisión) más las posiciones abiertas actuales, filtrando por símbolo y Magic Number.
- Al alcanzar el objetivo, el EA cierra todas las posiciones, elimina las órdenes pendientes, toma el equity actual como nuevo capital base, recalcula el objetivo y reinicia el cronómetro del ciclo. Muestra el resultado en el gráfico y en el registro de Expertos.
- El estado del ciclo se guarda en variables globales del terminal, por lo que sobrevive a reinicios:
  - `Grid_<MagicNumber>_InitCap`
  - `Grid_<MagicNumber>_TargetUSD`
  - `Grid_<MagicNumber>_StartTime`

### 6. Volumen dinámico

Si `InpDynamicDivisor` es mayor que 0, el volumen se calcula así:

```
volumen = (capital base / InpDynamicDivisor) x volumen mínimo del símbolo
```

El resultado se redondea hacia abajo al paso de volumen del bróker. Ejemplo: capital de 5.000, divisor 100 y volumen mínimo de 0,01 dan 0,50 lotes. El capital base solo cambia al terminar un ciclo, por lo que el volumen se mantiene constante durante el ciclo. Si el cálculo no da un valor válido, se usa `InpMinVolume`. Con divisor 0, el volumen es fijo e igual a `InpMinVolume`.

### 7. Protección contra gaps de mercado

Si `InpGapProtection` está activa, el EA detecta el último minuto antes de un cierre real de sesión (no aplica a mercados continuos). En ese momento, y como máximo una vez cada 5 minutos:

1. Elimina las órdenes pendientes del lado mayoritario.
2. Cierra posiciones mayoritarias con ganancia hasta igualar ambos lados.
3. Si aún hay desequilibrio, cierra posiciones mayoritarias con pérdida leve (a una distancia de su apertura menor o igual a la distancia de la grilla).
4. Si todavía queda diferencia, abre operaciones de mercado del lado minoritario hasta equilibrar.

Mientras la protección está activa, el EA no coloca nuevas órdenes de grilla.

## Parámetros

### Grid Settings

| Parámetro | Valor por defecto | Descripción |
|---|---|---|
| `InpDistance` | 10 | Distancia entre niveles, en unidades de precio. Con 0 o menos usa el ATR(14). |
| `InpTrailingStop` | 4 | Distancia del Trailing Stop, en unidades de precio. 0 lo desactiva. |
| `InpMagicNumber` | 12345678 | Identificador de las operaciones del EA. Debe ser único por cada instancia. |

### Equity Management

| Parámetro | Valor por defecto | Descripción |
|---|---|---|
| `InpTargetProfitPercent` | 5.0 | Objetivo de beneficio por ciclo, como porcentaje del capital base. |
| `InpStopAfterCycle` | false | Pensado para pausar el EA al terminar un ciclo. Ver "Limitaciones conocidas". |

### Dynamic Lot Sizing

| Parámetro | Valor por defecto | Descripción |
|---|---|---|
| `InpMinVolume` | 0.1 | Volumen base, usado como volumen fijo o como respaldo. |
| `InpDynamicDivisor` | 100 | Divisor del volumen dinámico. 0 usa volumen fijo. |

### Safety Layers

| Parámetro | Valor por defecto | Descripción |
|---|---|---|
| `InpMaxImbalance` | 3 | Límite de diferencia entre compras y ventas. 0 lo desactiva. |
| `InpTPImbalance` | 3 | Diferencia a partir de la cual el lado minoritario pierde su Take Profit. 0 lo desactiva. |
| `InpSafetyIndicator` | ADX | Indicador del Volatility Breaker: `ADX` (0 a 100) o `ATR` (unidades de precio). |
| `InpVolatilityThreshold` | 35 | Umbral del Volatility Breaker. 0 lo desactiva. |
| `InpGapProtection` | false | Activa la protección contra gaps al cierre de sesión. |

## Recomendaciones de uso

- **Unidades de precio:** `InpDistance` e `InpTrailingStop` se expresan en el precio del instrumento, no en pips ni puntos. Un valor de 10 es razonable en oro o índices, pero excesivo en pares de divisas como EURUSD. Ajústelos al símbolo.
- **Umbral del Breaker:** el valor 35 está pensado para ADX. Si cambia a ATR, reemplácelo por un valor en unidades de precio acorde al instrumento.
- **Instancias múltiples:** use un Magic Number distinto para cada gráfico.
- **Reinicio manual del ciclo:** como el capital base, el objetivo y la fecha de inicio quedan guardados, cambiar `InpTargetProfitPercent` no afecta al ciclo en curso. Para empezar desde cero, cierre las operaciones y elimine las variables globales `Grid_<MagicNumber>_*` desde el menú Herramientas > Variables globales (F3).

## Limitaciones conocidas

- `InpStopAfterCycle` está declarado pero no tiene efecto en la versión actual: el código nunca pone el EA en pausa, por lo que tras cada ciclo continúa operando.
- El mensaje de fin de ciclo muestra la unidad "USD" de forma fija, aunque la cuenta esté en otra divisa.
- Las variables globales del ciclo se identifican solo por Magic Number. Dos gráficos con el mismo Magic Number en símbolos distintos compartirían capital base y objetivo.
- Las variables globales de MetaTrader se eliminan tras 4 semanas sin uso. Si el EA permanece detenido más tiempo, el ciclo se reiniciará con los valores actuales de la cuenta.
- El EA no coloca Stop Loss fijo. La protección depende del Trailing Stop, del control de desequilibrio y del objetivo por ciclo.

## Estructura del código

| Elemento | Función |
|---|---|
| `OnInit` | Recupera o crea el estado del ciclo y carga los indicadores necesarios. |
| `OnTick` | Calcula el beneficio del ciclo, evalúa las capas de seguridad y gestiona la grilla. |
| `CountGrid` | Cuenta posiciones y órdenes pendientes de compra y venta. |
| `CalculateVolume` | Calcula el volumen según capital base y divisor. |
| `ManageImbalanceTPs` | Asigna o retira Take Profit según el desequilibrio. |
| `ApplyTrailingStopMaxProfit` | Aplica el Trailing Stop a la posición más rentable. |
| `ManageGapProtection` | Ejecuta la cobertura previa al cierre de sesión. |
| `CloseAllPositions`, `DeleteOrdersByType`, `RemoveAllTP` | Utilidades de cierre y limpieza. |

## Licencia y autoría

Copyright Quant Trader. Defina aquí la licencia de distribución que corresponda a su proyecto.
