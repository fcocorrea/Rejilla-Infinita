//+------------------------------------------------------------------+
//|                                              RejillaInfinita.mq5 |
//+------------------------------------------------------------------+
#property copyright "Quant Trader"
#property link      ""
#property version   "1.00"

#include <Trade\Trade.mqh>
#include <Trade\SymbolInfo.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\OrderInfo.mqh>

enum ENUM_SAFETY_INDICATOR
  {
   SAFETY_ADX = 0,  // ADX  – Fuerza de tendencia (valor absoluto 0-100)
   SAFETY_ATR = 1,  // ATR  – Volatilidad real  (unidades de precio)
  };

//--- Grid Settings ---
input group           "== Grid Settings =="
input double          InpDistance       = 10;          // Distancia entre niveles (unidades de precio)
input double          InpTrailingStop   = 4;           // Trailing Stop (unidades de precio, 0 = desactivado)
input ulong           InpMagicNumber    = 12345678;       // Magic Number del EA

//--- Equity Management ---
input group           "== Equity Management =="
input double          InpTargetProfitPercent = 5.0;     // Objetivo de beneficio (% sobre capital inicial)
input bool            InpStopAfterCycle      = false;   // Pausar EA al terminar ciclo (para retiros)

//--- Dynamic Lot Sizing ---
input group           "== Dynamic Lot Sizing =="
input double          InpMinVolume      = 0.1;         // Volumen mínimo / base (lotes)
input double          InpDynamicDivisor = 100;          // Divisor dinámico X (0 = volumen fijo)

//--- Safety Layers ---
input group           "== Safety Layers =="
input int                   InpMaxImbalance        = 3;            // Límite de desequilibrio de posiciones
input int                   InpTPImbalance         = 3;            // Umbral de protección de cobertura
input ENUM_SAFETY_INDICATOR InpSafetyIndicator     = SAFETY_ADX;   // Indicador del Volatility Breaker
input double                InpVolatilityThreshold = 35;           // Umbral del Volatility Breaker (ADX: 0-100 | ATR: unidades de precio)
input bool                  InpGapProtection       = false;        // Proteger contra Gaps de mercado

//--- Global Variables ---
CTrade         m_trade;
CSymbolInfo    m_symbol;
CPositionInfo  m_position;
COrderInfo     m_order;

double g_initial_capital = 0;      
double g_target_profit_usd = 0;    
datetime g_cycle_start_time = 0; // Cronómetro del ciclo

int            h_adx = INVALID_HANDLE;
int            h_atr = INVALID_HANDLE;
bool           g_ea_paused = false;

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
  {
   m_symbol.Name(_Symbol);
   m_symbol.Refresh();
   m_trade.SetExpertMagicNumber(InpMagicNumber);
   
   string prefix = "Grid_" + IntegerToString(InpMagicNumber);
   
   // --- 1. Inicializar Capital Base ---
   if(GlobalVariableCheck(prefix + "_InitCap"))
      g_initial_capital = GlobalVariableGet(prefix + "_InitCap");
   else 
     {
      g_initial_capital = AccountInfoDouble(ACCOUNT_BALANCE);
      if(g_initial_capital <= 0) g_initial_capital = 1000; 
      GlobalVariableSet(prefix + "_InitCap", g_initial_capital);
     }

   // --- 2. Inicializar Objetivo en USD ---
   if(GlobalVariableCheck(prefix + "_TargetUSD"))
      g_target_profit_usd = GlobalVariableGet(prefix + "_TargetUSD");
   else 
     {
      g_target_profit_usd = NormalizeDouble(g_initial_capital * (InpTargetProfitPercent / 100.0), 2);
      GlobalVariableSet(prefix + "_TargetUSD", g_target_profit_usd);
     }

   // --- 3. NUEVO: Recuperar Inicio de Ciclo ---
   if(GlobalVariableCheck(prefix + "_StartTime"))
      g_cycle_start_time = (datetime)GlobalVariableGet(prefix + "_StartTime");
   else 
     {
      g_cycle_start_time = TimeCurrent();
      GlobalVariableSet(prefix + "_StartTime", (double)g_cycle_start_time);
     }
   
   // Carga de Handles...
   // Volatility Breaker: cargar el indicador seleccionado por el usuario
   if(InpVolatilityThreshold > 0)
     {
      if(InpSafetyIndicator == SAFETY_ADX)
        {
         h_adx = iADXWilder(_Symbol, PERIOD_CURRENT, 14);
         if(h_adx == INVALID_HANDLE) { Print("Error al crear handle ADX"); return INIT_FAILED; }
        }
      else // SAFETY_ATR
        {
         h_atr = iATR(_Symbol, PERIOD_CURRENT, 14);
         if(h_atr == INVALID_HANDLE) { Print("Error al crear handle ATR (Breaker)"); return INIT_FAILED; }
        }
     }

   // ATR para distancia dinámica de grilla (independiente del Breaker)
   if(InpDistance <= 0)
     {
      if(h_atr == INVALID_HANDLE) // Solo crear si no fue creado ya por el Breaker
        {
         h_atr = iATR(_Symbol, PERIOD_CURRENT, 14);
         if(h_atr == INVALID_HANDLE) { Print("Error al crear handle ATR (Distancia)"); return INIT_FAILED; }
        }
     }
     
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(h_adx != INVALID_HANDLE) IndicatorRelease(h_adx);
   if(h_atr != INVALID_HANDLE) IndicatorRelease(h_atr);
  }

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
  {
   // Frenamos al AE si está pausado tras completar un ciclo
   if(g_ea_paused) return; 
   
   m_symbol.RefreshRates();

   double current_equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double current_balance = AccountInfoDouble(ACCOUNT_BALANCE);
   string prefix = "Grid_" + IntegerToString(InpMagicNumber);

 // --- NUEVO PASO A Y B: CÁLCULO DE BENEFICIO TOTALMENTE AISLADO ---
   double closed_profit = 0;
   
   // Sumar ganancia del historial cerrado en ESTE ciclo, ESTE símbolo y ESTE Magic Number
   if(HistorySelect(g_cycle_start_time, TimeCurrent() + 60)) 
     {
      for(int i = 0; i < HistoryDealsTotal(); i++)
        {
         ulong deal_ticket = HistoryDealGetTicket(i);
         if(HistoryDealGetInteger(deal_ticket, DEAL_MAGIC) == InpMagicNumber && 
            HistoryDealGetString(deal_ticket, DEAL_SYMBOL) == _Symbol)
           {
            closed_profit += HistoryDealGetDouble(deal_ticket, DEAL_PROFIT) + 
                             HistoryDealGetDouble(deal_ticket, DEAL_SWAP) + 
                             HistoryDealGetDouble(deal_ticket, DEAL_COMMISSION);
           }
        }
     }
     
   // Sumar ganancia flotante de ESTE bot
   double floating_profit = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         // 1. Sumar Ganancia pura y Swap
         floating_profit += m_position.Profit() + m_position.Swap();
         
         // 2. CORRECCIÓN: Sumar Comisiones escaneando los "Deals" exactos de esta posición
         long pos_id = m_position.Identifier();
         if(HistorySelectByPosition(pos_id)) // Filtramos el historial solo para esta posición
           {
            int deals_total = HistoryDealsTotal();
            for(int d = 0; d < deals_total; d++)
              {
               ulong deal_ticket = HistoryDealGetTicket(d);
               floating_profit += HistoryDealGetDouble(deal_ticket, DEAL_COMMISSION);
              }
           }
        }
     }
     
   double total_cycle_profit = closed_profit + floating_profit;
   double X = g_target_profit_usd - total_cycle_profit;

   // --- PASO C: VERIFICAR FIN DE CICLO ---
   if(X <= 0)
     {
      CloseAllPositions();
      DeleteAllPendingOrders();
      
      // Reiniciamos todo para el nuevo ciclo
      g_initial_capital = AccountInfoDouble(ACCOUNT_EQUITY); // Se ajusta al capital total post-ciclo
      g_target_profit_usd = NormalizeDouble(g_initial_capital * (InpTargetProfitPercent / 100.0), 2);
      g_cycle_start_time = TimeCurrent(); // Reseteamos el cronómetro
      
      GlobalVariableSet(prefix + "_InitCap", g_initial_capital);
      GlobalVariableSet(prefix + "_TargetUSD", g_target_profit_usd);
      GlobalVariableSet(prefix + "_StartTime", (double)g_cycle_start_time);
      
      string mensaje = "=== CICLO COMPLETADO ===\n" +
                       "Beneficio Neto: " + DoubleToString(total_cycle_profit, 2) + " USD\n" +
                       "Nuevo objetivo: " + DoubleToString(g_target_profit_usd, 2) + " USD";
      Comment(mensaje);
      Print(mensaje);
      return;
     }
     
   // 1. Obtener Distancia Dinámica o Fija
   double current_distance = InpDistance;
   if(current_distance <= 0) current_distance = GetATRValue();
   if(current_distance <= 0) return; // Failsafe
   
   // Escudo Institucional de GAP
   if(ManageGapProtection(current_distance)) return;
   
   // 2 & 3. Calcular métricas de la grilla
   int active_buys = 0, pending_buys = 0;
   int active_sells = 0, pending_sells = 0;
   CountGrid(active_buys, pending_buys, active_sells, pending_sells);
   
   int total_buys = active_buys + pending_buys;
   int total_sells = active_sells + pending_sells;
   int diff_buy_sell = total_buys - total_sells;
   int diff_sell_buy = total_sells - total_buys;
     
   // 8. Breaker de Volatilidad (ADX o ATR según InpSafetyIndicator)
   bool adx_breaker_active = false;  // Nombre conservado para no alterar el resto del flujo
   if(InpVolatilityThreshold > 0 && (active_buys > 0 || active_sells > 0))
     {
      double breaker_val   = 0;
      bool   threshold_hit = false;

      switch(InpSafetyIndicator)
        {
         case SAFETY_ADX:
            breaker_val   = GetADXValue();
            threshold_hit = (breaker_val >= InpVolatilityThreshold);
            break;

         case SAFETY_ATR:
            breaker_val   = GetATRValue();
            threshold_hit = (breaker_val >= InpVolatilityThreshold);
            break;

         default:
            threshold_hit = false;
            break;
        }

      if(threshold_hit)
        {
         RemoveAllTP(); // Quitamos TPs para dejar correr o no cerrar prematuramente
         adx_breaker_active = true;

         // Purga basada SOLO en operaciones ACTIVAS reales
         if(active_buys == active_sells)
           {
            DeleteAllPendingOrders();
           }
         else if(active_buys > active_sells)
           {
            DeleteOrdersByType(ORDER_TYPE_BUY_STOP);
           }
         else if(active_sells > active_buys)
           {
            DeleteOrdersByType(ORDER_TYPE_SELL_STOP);
           }
        }
     }
     
   // Validar volumen dinámico truncado (Fijado por ciclo)
   double lot = CalculateVolume();
   
   // 4. Ninguna posición abierta o pendiente
   if(total_buys == 0 && total_sells == 0)
     {
      double buy_price = m_symbol.Ask() + (current_distance / 2.0);
      double sell_price = m_symbol.Bid() - (current_distance / 2.0);
      
      m_trade.BuyStop(lot, buy_price, _Symbol, 0, buy_price + current_distance);
      m_trade.SellStop(lot, sell_price, _Symbol, 0, sell_price - current_distance);
      return;
     }
     
   // 5. Hay operaciones abiertas o pendientes
   if(total_buys > 0 || total_sells > 0)
     {
      // 5.1 Compras
      bool can_place_buy = true;
      if(InpMaxImbalance > 0 && (diff_buy_sell + 1) >= InpMaxImbalance) can_place_buy = false;
      if(HasOrdersInRange(ORDER_TYPE_BUY_STOP, m_symbol.Bid(), m_symbol.Bid() + (current_distance * 2.0))) can_place_buy = false;
      
      // Regla de minoría bajo ADX (Evaluando SOLO activas para evitar Ping-Pong)
      if(adx_breaker_active && active_buys >= active_sells) can_place_buy = false; 
      
      if(can_place_buy)
        {
         double p_ask = m_symbol.Ask() + current_distance;
         double target_tp = adx_breaker_active ? 0 : p_ask + current_distance;
         m_trade.BuyStop(lot, p_ask, _Symbol, 0, target_tp);
        }
        
      // 5.2 Ventas
      bool can_place_sell = true;
      if(InpMaxImbalance > 0 && (diff_sell_buy + 1) >= InpMaxImbalance) can_place_sell = false;
      if(HasOrdersInRange(ORDER_TYPE_SELL_STOP, m_symbol.Ask() - (current_distance * 2.0), m_symbol.Ask())) can_place_sell = false;
      
      // Regla de minoría bajo ADX (Evaluando SOLO activas para evitar Ping-Pong)
      if(adx_breaker_active && active_sells >= active_buys) can_place_sell = false;
      
      if(can_place_sell)
        {
         double p_bid = m_symbol.Bid() - current_distance;
         double target_tp = adx_breaker_active ? 0 : p_bid - current_distance;
         m_trade.SellStop(lot, p_bid, _Symbol, 0, target_tp);
        }
     }
     
   // Consideración 2: Imbalance Máximo estructural
   if(InpMaxImbalance > 0)
     {
      if(diff_buy_sell >= InpMaxImbalance) DeleteOrdersByType(ORDER_TYPE_BUY_STOP);
      if(diff_sell_buy >= InpMaxImbalance) DeleteOrdersByType(ORDER_TYPE_SELL_STOP);
     }
     
   // --- PROTECCIÓN DEL FLUJO ---
   if(!adx_breaker_active)
     {
      // 6 & 7. Gestión de TPs según Imbalance
      if(InpTPImbalance > 0) ManageImbalanceTPs(diff_buy_sell, diff_sell_buy, current_distance);
      else ReassignDefaultTPs(current_distance);

      // Consideración 8: Trailing Stop
      if(InpTrailingStop > 0) ApplyTrailingStopMaxProfit(current_distance, diff_buy_sell, diff_sell_buy);
     }
  }
  
//+------------------------------------------------------------------+
//| Funciones de Soporte                                             |
//+------------------------------------------------------------------+
void CountGrid(int &a_buys, int &p_buys, int &a_sells, int &p_sells)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         if(m_position.PositionType() == POSITION_TYPE_BUY) a_buys++;
         else if(m_position.PositionType() == POSITION_TYPE_SELL) a_sells++;
        }
     }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(m_order.SelectByIndex(i) && m_order.Symbol() == _Symbol && m_order.Magic() == InpMagicNumber)
        {
         if(m_order.OrderType() == ORDER_TYPE_BUY_STOP || m_order.OrderType() == ORDER_TYPE_BUY_LIMIT) p_buys++;
         else if(m_order.OrderType() == ORDER_TYPE_SELL_STOP || m_order.OrderType() == ORDER_TYPE_SELL_LIMIT) p_sells++;
        }
     }
  }

double CalculateVolume()
  {
   double min_vol = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vol = InpMinVolume;
   
   if(InpDynamicDivisor > 0)
     {
      // Volumen establecido al inicio del ciclo
      double vol_base = (g_initial_capital / InpDynamicDivisor) * min_vol;
            
      // Truncamos (MathFloor) al step del bróker
      vol = MathFloor(vol_base / step) * step;
     }
     
   // Corrección y validación de errores
   if(vol < min_vol || MathIsValidNumber(vol) == false) vol = InpMinVolume;
   if(vol < min_vol) vol = min_vol; // Último seguro
   
   return vol;
  }

bool HasOrdersInRange(ENUM_ORDER_TYPE type, double low_price, double high_price)
  {
   // Chequea tanto órdenes pendientes como posiciones activas en el rango
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(m_order.SelectByIndex(i) && m_order.Symbol() == _Symbol && m_order.Magic() == InpMagicNumber)
        {
         if(m_order.OrderType() == type && m_order.PriceOpen() >= low_price && m_order.PriceOpen() <= high_price)
            return true;
        }
     }
   // Para cumplir con "posiciones activas y pendientes", chequeamos posiciones en el rango
   ENUM_POSITION_TYPE p_type = (type == ORDER_TYPE_BUY_STOP) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         if(m_position.PositionType() == p_type && m_position.PriceOpen() >= low_price && m_position.PriceOpen() <= high_price)
            return true;
        }
     }
   return false;
  }

void ManageImbalanceTPs(int diff_buy_sell, int diff_sell_buy, double distance)
  {
   double stop_level = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         ulong ticket = m_position.Ticket();
         double open_price = m_position.PriceOpen();
         double current_tp = m_position.TakeProfit();
         double current_sl = m_position.StopLoss();
         
         if(m_position.PositionType() == POSITION_TYPE_SELL)
           {
            // --- Solo elimina si el parámetro es mayor a 0 ---
            if(InpTPImbalance > 0 && diff_buy_sell >= InpTPImbalance)
              {
               if(current_tp > 0) m_trade.PositionModify(ticket, current_sl, 0); 
              }
            else
              {
               double target_tp = NormalizeDouble(open_price - distance, _Digits);
               if(current_sl > 0 && current_sl <= target_tp + stop_level) continue;
               double current_ask = m_symbol.Ask();
               if(target_tp > current_ask - stop_level) continue; 
                 
               if(current_tp == 0 || MathAbs(current_tp - target_tp) > _Point) 
                  m_trade.PositionModify(ticket, current_sl, target_tp);
              }
           }
         else if(m_position.PositionType() == POSITION_TYPE_BUY)
           {
            // --- Solo elimina si el parámetro es mayor a 0 ---
            if(InpTPImbalance > 0 && diff_sell_buy >= InpTPImbalance)
              {
               if(current_tp > 0) m_trade.PositionModify(ticket, current_sl, 0); 
              }
            else
              {
               double target_tp = NormalizeDouble(open_price + distance, _Digits);
               if(current_sl > 0 && current_sl >= target_tp - stop_level) continue;
               double current_bid = m_symbol.Bid();
               if(target_tp < current_bid + stop_level) continue; 
                 
               if(current_tp == 0 || MathAbs(current_tp - target_tp) > _Point) 
                  m_trade.PositionModify(ticket, current_sl, target_tp);
              }
           }
        }
     }
  }

void ApplyTrailingStopMaxProfit(double ts_distance, int diff_buy_sell, int diff_sell_buy)
  {
   double max_profit = -999999;
   ulong best_ticket = 0;
   
   // Encontrar la operación de mayor ganancia
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         // --- NUEVA VALIDACIÓN: Ignorar la clase minoritaria ---
         if(InpTPImbalance > 0)
           {
            // Si las Ventas son minoría, no las consideramos para el Trailing Stop
            if(m_position.PositionType() == POSITION_TYPE_SELL && diff_buy_sell >= InpTPImbalance) continue;
            
            // Si las Compras son minoría, no las consideramos para el Trailing Stop
            if(m_position.PositionType() == POSITION_TYPE_BUY && diff_sell_buy >= InpTPImbalance) continue;
           }
         // ------------------------------------------------------

         if(m_position.Profit() > max_profit)
           {
            max_profit = m_position.Profit();
            best_ticket = m_position.Ticket();
           }
        }
     }
     
   // Aplicar Trailing Stop a la operación ganadora
   if(best_ticket > 0 && m_position.SelectByTicket(best_ticket))
     {
      double current_tp = m_position.TakeProfit();
      double sl = m_position.StopLoss();
      double stop_level = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
      
      double new_tp = current_tp; 
      
      if(m_position.PositionType() == POSITION_TYPE_BUY)
        {
         double new_sl = NormalizeDouble(m_symbol.Bid() - InpTrailingStop, _Digits);
         
         if(current_tp > 0 && new_sl >= current_tp - stop_level) 
           {
            new_tp = 0; 
           }
         
         if(new_sl > sl && new_sl > m_position.PriceOpen()) 
            m_trade.PositionModify(best_ticket, new_sl, new_tp);
        }
      else if(m_position.PositionType() == POSITION_TYPE_SELL)
        {
         double new_sl = NormalizeDouble(m_symbol.Ask() + InpTrailingStop, _Digits);
         
         if(current_tp > 0 && new_sl <= current_tp + stop_level) 
           {
            new_tp = 0; 
           }
         
         if((sl == 0 || new_sl < sl) && new_sl < m_position.PriceOpen()) 
            m_trade.PositionModify(best_ticket, new_sl, new_tp);
        }
     }
  }

// --- Utilidades Menores ---
void RemoveAllTP()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
         if(m_position.TakeProfit() > 0) m_trade.PositionModify(m_position.Ticket(), 0, 0);
     }
  }

void ReassignDefaultTPs(double distance) { ManageImbalanceTPs(0, 0, distance); }

void DeleteAllPendingOrders() { DeleteOrdersByType(WRONG_VALUE); }

void DeleteOrdersByType(ENUM_ORDER_TYPE target_type)
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(m_order.SelectByIndex(i) && m_order.Symbol() == _Symbol && m_order.Magic() == InpMagicNumber)
        {
         if(target_type == WRONG_VALUE || m_order.OrderType() == target_type)
            m_trade.OrderDelete(m_order.Ticket());
        }
     }
  }

void CloseAllPositions()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
         m_trade.PositionClose(m_position.Ticket());
     }
  }

double GetADXValue()
  {
   double buffer[]; ArraySetAsSeries(buffer, true);
   if(CopyBuffer(h_adx, 0, 0, 1, buffer) > 0) return buffer[0];
   return 0;
  }

double GetATRValue()
  {
   double buffer[]; ArraySetAsSeries(buffer, true);
   if(CopyBuffer(h_atr, 0, 0, 1, buffer) > 0) return buffer[0];
   return 0;
  }
  
bool IsMarketClosingSoon(int seconds_warning)
  {
   datetime current_time = TimeCurrent();
   MqlDateTime dt;
   TimeToStruct(current_time, dt);
   
   datetime day_start = current_time - (dt.hour * 3600 + dt.min * 60 + dt.sec);
   
   // Escanear las sesiones del día actual
   for(uint i=0; i<5; i++)
     {
      datetime start, end;
      if(SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)dt.day_of_week, i, start, end))
        {
         datetime session_end_time = day_start + end;
         int diff = (int)(session_end_time - current_time);
         
         // Si estamos dentro del tiempo de advertencia (ej. último minuto)
         if(diff > 0 && diff <= seconds_warning)
           {
            // Verificar si hay una sesión inmediatamente después (mercado continuo como Crypto)
            bool has_next = false;
            datetime next_start, next_end;
            
            if(SymbolInfoSessionTrade(_Symbol, (ENUM_DAY_OF_WEEK)dt.day_of_week, i+1, next_start, next_end))
              {
               if(next_start == end) has_next = true;
              }
            else if(end == 86400) // Termina a medianoche, revisamos el día de mañana
              {
               ENUM_DAY_OF_WEEK tomorrow = (ENUM_DAY_OF_WEEK)((dt.day_of_week + 1) % 7);
               if(SymbolInfoSessionTrade(_Symbol, tomorrow, 0, next_start, next_end))
                 {
                  if(next_start == 0) has_next = true;
                 }
              }
            
            if(!has_next) return true; // Es un cierre real con Gap inminente
           }
        }
     }
   return false;
  }
  
bool ManageGapProtection(double distance)
  {
   if(!InpGapProtection) return false; 
   
   if(!IsMarketClosingSoon(60)) return false; 
   
   static datetime last_exec_time = 0;
   
   if(TimeCurrent() - last_exec_time < 300) return true; 
   
   last_exec_time = TimeCurrent();
   Print("=== ALERTA: CIERRE DE MERCADO EN 1 MINUTO. INICIANDO HEDGING DE GAP ===");
   
   int a_buys = 0, p_buys = 0, a_sells = 0, p_sells = 0;
   CountGrid(a_buys, p_buys, a_sells, p_sells);
   
   int active_diff = a_buys - a_sells;
   if(active_diff == 0) return true; // <-- CORREGIDO: Escudo activo, grilla bloqueada
   
   ENUM_POSITION_TYPE majority = (active_diff > 0) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   ENUM_POSITION_TYPE minority = (active_diff > 0) ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   int imbalance = MathAbs(active_diff);
   
   if(majority == POSITION_TYPE_BUY) DeleteOrdersByType(ORDER_TYPE_BUY_STOP);
   else DeleteOrdersByType(ORDER_TYPE_SELL_STOP);
   
   // PASO 3: Cerrar mayoritarias con ganancia
   for(int i = PositionsTotal() - 1; i >= 0 && imbalance > 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         if(m_position.PositionType() == majority && m_position.Profit() > 0)
           {
            if(m_trade.PositionClose(m_position.Ticket())) imbalance--;
           }
        }
     }
     
   if(imbalance == 0) return true; // <-- CORREGIDO: Escudo activo
   
   // PASO 4.1: Cerrar mayoritarias con pérdida leve (<= InpDistance)
   for(int i = PositionsTotal() - 1; i >= 0 && imbalance > 0; i--)
     {
      if(m_position.SelectByIndex(i) && m_position.Symbol() == _Symbol && m_position.Magic() == InpMagicNumber)
        {
         if(m_position.PositionType() == majority)
           {
            double current_price = (majority == POSITION_TYPE_BUY) ? m_symbol.Bid() : m_symbol.Ask();
            double open_price = m_position.PriceOpen();
            double price_diff = MathAbs(open_price - current_price);
            
            if(price_diff <= distance)
              {
               if(m_trade.PositionClose(m_position.Ticket())) imbalance--;
              }
           }
        }
     }
     
   if(imbalance == 0) return true; // <-- Escudo activo
   
   // PASO 4.2: Operar la clase minoritaria a MERCADO hasta lograr equilibrio
   double lot = CalculateVolume(); 
   for(int i = 0; i < imbalance; i++)
     {
      if(minority == POSITION_TYPE_BUY)
         m_trade.Buy(lot, _Symbol, m_symbol.Ask(), 0, 0); 
      else
         m_trade.Sell(lot, _Symbol, m_symbol.Bid(), 0, 0); 
     }
     
   Print("=== PROTECCIÓN DE GAP COMPLETADA. EQUILIBRIO FORZADO. ===");
   
   return true; 
  }
//+------------------------------------------------------------------+
