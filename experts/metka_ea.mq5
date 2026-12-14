//+------------------------------------------------------------------+
//|                                                     metka_ea.mq5 |
//|           Советник: торгует по сигналам индикатора metka           |
//|           Берёт индикатор с графика, 1 позиция на сигнал          |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "3.00"
#property description "EA торгует по стрелкам индикатора Metka (с графіка)"

#include <Trade\Trade.mqh>

//═══════════════════════════════════════════════════════════════
// ОСНОВНІ ПАРАМЕТРИ
//═══════════════════════════════════════════════════════════════
input double InpLotSize       = 1.0;    // Лот (фіксований)
input bool   InpRiskLot       = false;  // Лот = % від балансу (ризик по стопу)
input int    InpTP            = 100;    // Take Profit (пунктів)
input int    InpSL            = 7000;   // Stop Loss (пунктів)
input bool   InpDirectBuy     = true;   // Прямий BUY (фолс = відкривати SELL на BUY сигнал)
input bool   InpDirectSell    = true;   // Прямий SELL (фолс = відкривати BUY на SELL сигнал)

input bool   InpTradeBuy      = true;   // Торгувати BUY сигнали
input bool   InpTradeSell     = true;   // Торгувати SELL сигнали
input bool   InpTradeStrongBuy  = true;  // Торгувати сильні BUY
input bool   InpTradeStrongSell = true;   // Торгувати сильні SELL


//═══════════════════════════════════════════════════════════════
// КОНТР-ОРДЕР
//═══════════════════════════════════════════════════════════════
input bool   InpCounter       = false;  // Контр-ордер: вкл/викл
input double InpCounterLot    = 1.0;    // Контр-ордер: лот
input int    InpCounterTP     = 100;    // Контр-ордер: Take Profit (пунктів)
input int    InpCounterSL     = 1450;   // Контр-ордер: Stop Loss (пунктів)
input int    InpCounterDelay  = 0;      // Контр-ордер: відступ проти позиції (пунктів, 0=одразу)

//═══════════════════════════════════════════════════════════════
// ВІДКЛАДЕНИЙ ОРДЕР
//═══════════════════════════════════════════════════════════════
bool   InpPending       = false;  // Відкладений ордер: вкл/викл
int    InpPendingOffset = 30;     // Відкладений: відступ (пунктів)

//═══════════════════════════════════════════════════════════════
// ТРЕЙЛІНГ СТОП
//═══════════════════════════════════════════════════════════════
input bool   InpTrailing      = false;  // Трейлінг стоп: вкл/викл
input int    InpTrailActivate = 100;    // Трейлінг: активація (пунктів прибутку)
input int    InpTrailStep     = 10;     // Трейлінг: розмір (пунктів)

//--- Лот від балансу: скільки відсотків балансу втрачаємо, якщо стоп.
//    Параметром не виношу — порогу місце в коді. 2% — класична межа.
const double RISK_PCT = 2.0;

//═══════════════════════════════════════════════════════════════
// MAGIC NUMBER — присвоюється сам
//═══════════════════════════════════════════════════════════════
//--- Параметром не виношу: номер — не налаштування, а підпис копії.
//    Беремо її з символу й таймфрейму графіка, тому після
//    перезапуску терміналу той самий графік отримує той самий номер
//    і радник не втрачає свої позиції. Різні графіки — різні номери,
//    копії не чіпають чужих позицій і ордерів.
const ulong MAGIC_BASE = 202612000000;

ulong MakeMagic()
{
   string key = _Symbol + "|" + IntegerToString((int)_Period);
   ulong  h   = 0xcbf29ce484222325;          // FNV-1a 64: offset basis
   int    n   = StringLen(key);
   for(int i = 0; i < n; i++)
   {
      h ^= (ulong)StringGetCharacter(key, i);
      h *= 0x100000001b3;                   // FNV-1a 64: prime
   }
   return(MAGIC_BASE + h % 1000000);         // 202612000000..202612999999
}

ulong    g_magic = 0;            // номер цієї копії
string   g_gvKey = "";           // своя комірка часу останнього сигналу

CTrade   trade;
int      hIndicator;
datetime lastSignalTime;
int      g_counterDir    = 0;    // pending counter: 1=buy, -1=sell
double   g_counterEntry  = 0;    // entry price of main position
bool     g_counterPlaced = false;

//+------------------------------------------------------------------+
int FindChartIndicator()
{
   int total = ChartIndicatorsTotal(0, 0);
   for(int i = 0; i < total; i++)
   {
      string name = ChartIndicatorName(0, 0, i);
      if(StringFind(name, "Metka") >= 0)
         return ChartIndicatorGet(0, 0, name);
   }
   return INVALID_HANDLE;
}

//+------------------------------------------------------------------+
ENUM_ORDER_TYPE_FILLING DetectFilling()
{
   uint fill = (uint)SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
   if((fill & SYMBOL_FILLING_FOK) != 0) return ORDER_FILLING_FOK;
   if((fill & SYMBOL_FILLING_IOC) != 0) return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;
}

//+------------------------------------------------------------------+
// Буфери Metka: 0=Buy, 2=Sell, 4=StrongBuy, 6=StrongSell (1,3,5,7 — кольори)
// Повертає 2=strong buy, 1=buy, -2=strong sell, -1=sell, 0=немає стрілки
int ReadSignalDir(int shift)
{
   double buy[], sell[], sbuy[], ssell[];
   if(CopyBuffer(hIndicator, 0, shift, 1, buy)   <= 0) return 0;
   if(CopyBuffer(hIndicator, 2, shift, 1, sell)  <= 0) return 0;
   if(CopyBuffer(hIndicator, 4, shift, 1, sbuy)  <= 0) return 0;
   if(CopyBuffer(hIndicator, 6, shift, 1, ssell) <= 0) return 0;

   if(sbuy[0]  != EMPTY_VALUE) return 2;
   if(buy[0]   != EMPTY_VALUE) return 1;
   if(ssell[0] != EMPTY_VALUE) return -2;
   if(sell[0]  != EMPTY_VALUE) return -1;
   return 0;
}

datetime FindLastExistingSignalTime()
{
   if(hIndicator != INVALID_HANDLE)
      for(int s = 1; s < 500; s++)
         if(ReadSignalDir(s) != 0)
            return iTime(_Symbol, _Period, s);
   // no existing arrow: return time of last closed bar (NOT TimeCurrent),
   // so a fresh arrow forming on the next bar close is NOT skipped due to
   // attach happening mid-bar.
   datetime t1 = iTime(_Symbol, _Period, 1);
   if(t1 > 0) return t1;
   return 0;
}

//+------------------------------------------------------------------+
//| Лот під ризик RISK_PCT% балансу при стопі slPoints.               |
//| Вимкнено або стопа немає — повертає фіксований лот.               |
//| Зверху обмежено вільною маржею (90%), щоб не ловити 10019.        |
//+------------------------------------------------------------------+
double CalcLot(const int slPoints, const double fixedLot)
{
   if(!InpRiskLot)
      return(fixedLot);

   if(slPoints <= 0)
   {
      Print("metka_ea: лот від балансу потребує стопа (SL=0) — беру фіксований ", fixedLot);
      return(fixedLot);
   }

   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step <= 0) step = (minLot > 0 ? minLot : 0.01);

   //--- збиток на 1 лот, якщо ціна пройде стоп
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickVal <= 0 || tickSize <= 0)
   {
      Print("metka_ea: немає tick value/size — беру фіксований лот ", fixedLot);
      return(fixedLot);
   }
   double lossPerLot = slPoints * _Point / tickSize * tickVal;
   if(lossPerLot <= 0)
      return(fixedLot);

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double lot     = MathFloor(balance * RISK_PCT / 100.0 / lossPerLot / step) * step;

   //--- стеля по вільній маржі
   double marginPerLot = 0;
   double price = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(OrderCalcMargin(ORDER_TYPE_BUY, _Symbol, 1.0, price, marginPerLot) && marginPerLot > 0)
   {
      double byMargin = MathFloor(AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.9
                                  / marginPerLot / step) * step;
      if(byMargin < lot) lot = byMargin;
   }

   if(lot < minLot) lot = minLot;   // нижче мінімуму торгувати нічим
   if(lot > maxLot) lot = maxLot;
   lot = NormalizeDouble(lot, 2);

   double realPct = (balance > 0 ? 100.0 * lot * lossPerLot / balance : 0);
   PrintFormat("metka_ea: лот %.2f — ризик %.1f%% від балансу %.2f (стоп %d пт = %.2f на лот)",
               lot, realPct, balance, slPoints, lossPerLot);
   if(realPct > RISK_PCT * 1.5)
      PrintFormat("metka_ea: УВАГА — мінімальний лот %.2f ризикує %.1f%%, а цілі %.1f%%",
                  minLot, realPct, RISK_PCT);

   return(lot);
}

//+------------------------------------------------------------------+
int OnInit()
{
   g_magic = MakeMagic();
   g_gvKey = "MetkaEA_LastSig_" + IntegerToString((long)g_magic);
   trade.SetExpertMagicNumber(g_magic);
   Print("metka_ea: magic ", g_magic, " — присвоєно автоматично (",
         _Symbol, " ", EnumToString((ENUM_TIMEFRAMES)_Period), ")");
   trade.SetDeviationInPoints(20);
   trade.SetTypeFilling(DetectFilling());

   hIndicator = FindChartIndicator();

   if(hIndicator == INVALID_HANDLE)
      Print("metka_ea: індикатор Metka не знайдено, чекаємо...");
   else
      Print("metka_ea: індикатор знайдено, SL=", InpSL, " TP=", InpTP,
            " pending=", InpPending, " trailing=", InpTrailing);
   datetime savedTime = (datetime)GlobalVariableGet(g_gvKey);
   datetime foundTime = FindLastExistingSignalTime();
   lastSignalTime = MathMax(savedTime, foundTime);
   Print("metka_ea: skip existing signals before ", lastSignalTime,
         " (saved=", savedTime, " found=", foundTime, ")");

   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(InpTrailing)
      ManageTrailing();

   if(hIndicator == INVALID_HANDLE)
   {
      hIndicator = FindChartIndicator();
      if(hIndicator != INVALID_HANDLE)
         Print("metka_ea: індикатор знайдено");
      return;
   }

   // delayed counter order
   if(InpCounter && InpCounterDelay > 0 && g_counterDir != 0 && !g_counterPlaced)
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double dist = 0;
      if(g_counterDir == -1) // counter sell after buy → check if price dropped
         dist = g_counterEntry - bid;
      else                   // counter buy after sell → check if price rose
         dist = ask - g_counterEntry;

      if(dist >= InpCounterDelay * _Point)
      {
         if(g_counterDir == -1) OpenCounterSell();
         else                   OpenCounterBuy();
         g_counterPlaced = true;
         g_counterDir = 0;
      }
   }

   // читаємо стрілку прямо з буферів індикатора на своєму графіку (бар 1),
   // а не з GlobalVariable: їх перезаписують копії Metka на інших графіках
   datetime sigTime = iTime(_Symbol, _Period, 1);
   if(sigTime == 0 || sigTime <= lastSignalTime)
      return;

   int sigDir = ReadSignalDir(1);
   if(sigDir == 0)
      return;

   // sigDir: 1=buy, 2=strong buy, -1=sell, -2=strong sell
   bool isBuy       = (sigDir == 1);
   bool isStrongBuy = (sigDir == 2);
   bool isSell       = (sigDir == -1);
   bool isStrongSell = (sigDir == -2);

   // determine if signal passes strong filter
   bool sigIsBuy  = isBuy || (isStrongBuy  && InpTradeStrongBuy);
   bool sigIsSell = isSell || (isStrongSell && InpTradeStrongSell);

   if(!sigIsBuy && !sigIsSell)
   {
      PrintFormat("metka_ea: SKIP (strong filter) sigTime=%s dir=%d StrongBuy=%d StrongSell=%d",
                  TimeToString(sigTime), sigDir, InpTradeStrongBuy, InpTradeStrongSell);
      lastSignalTime = sigTime;
      GlobalVariableSet(g_gvKey, (double)lastSignalTime);
      return;
   }

   // determine actual trade direction
   // InpDirectBuy=false → on BUY signal open SELL; InpDirectSell=false → on SELL signal open BUY
   bool doOpenBuy  = false;
   bool doOpenSell = false;

   if(sigIsBuy)
   {
      if(InpDirectBuy)  doOpenBuy  = InpTradeBuy;
      else              doOpenSell = InpTradeSell;
   }
   if(sigIsSell)
   {
      if(InpDirectSell) doOpenSell = InpTradeSell;
      else              doOpenBuy  = InpTradeBuy;
   }

   if(!doOpenBuy && !doOpenSell)
   {
      PrintFormat("metka_ea: SKIP (trade flags) sigTime=%s dir=%d TradeBuy=%d TradeSell=%d DirectBuy=%d DirectSell=%d",
                  TimeToString(sigTime), sigDir,
                  InpTradeBuy, InpTradeSell, InpDirectBuy, InpDirectSell);
      lastSignalTime = sigTime;
      GlobalVariableSet(g_gvKey, (double)lastSignalTime);
      return;
   }

   lastSignalTime = sigTime;
   GlobalVariableSet(g_gvKey, (double)lastSignalTime);

   PrintFormat("metka_ea: SIGNAL sigTime=%s dir=%d openBuy=%d openSell=%d",
               TimeToString(sigTime), sigDir, doOpenBuy, doOpenSell);

   DeletePendingOrders();

   if(doOpenBuy)
   {
      OpenBuy();
      if(InpCounter)
      {
         if(InpCounterDelay == 0)
            OpenCounterSell();
         else
         {
            g_counterDir = -1;
            g_counterEntry = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            g_counterPlaced = false;
         }
      }
   }
   if(doOpenSell)
   {
      OpenSell();
      if(InpCounter)
      {
         if(InpCounterDelay == 0)
            OpenCounterBuy();
         else
         {
            g_counterDir = 1;
            g_counterEntry = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            g_counterPlaced = false;
         }
      }
   }
}

//+------------------------------------------------------------------+
void OpenBuy()
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double lot = CalcLot(InpSL, InpLotSize);

   if(InpPending)
   {
      double price = NormalizeDouble(ask - InpPendingOffset * _Point, _Digits);
      double sl = InpSL > 0 ? NormalizeDouble(price - InpSL * _Point, _Digits) : 0;
      double tp = InpTP > 0 ? NormalizeDouble(price + InpTP * _Point, _Digits) : 0;

      if(!trade.BuyLimit(lot, price, _Symbol, sl, tp, 0, 0, "Metka BUY Limit"))
         PrintFormat("BUY LIMIT FAIL: %d %s", trade.ResultRetcode(), trade.ResultComment());
      else
         PrintFormat("metka_ea: BUY LIMIT @ %.2f SL=%.2f TP=%.2f lot=%.2f", price, sl, tp, lot);
   }
   else
   {
      double sl = InpSL > 0 ? NormalizeDouble(ask - InpSL * _Point, _Digits) : 0;
      double tp = InpTP > 0 ? NormalizeDouble(ask + InpTP * _Point, _Digits) : 0;

      if(!trade.Buy(lot, _Symbol, ask, sl, tp, "Metka BUY"))
         PrintFormat("BUY FAIL: %d %s", trade.ResultRetcode(), trade.ResultComment());
      else
         PrintFormat("metka_ea: BUY @ %.2f SL=%.2f TP=%.2f lot=%.2f", ask, sl, tp, lot);
   }
}

//+------------------------------------------------------------------+
void OpenSell()
{
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double lot = CalcLot(InpSL, InpLotSize);

   if(InpPending)
   {
      double price = NormalizeDouble(bid + InpPendingOffset * _Point, _Digits);
      double sl = InpSL > 0 ? NormalizeDouble(price + InpSL * _Point, _Digits) : 0;
      double tp = InpTP > 0 ? NormalizeDouble(price - InpTP * _Point, _Digits) : 0;

      if(!trade.SellLimit(lot, price, _Symbol, sl, tp, 0, 0, "Metka SELL Limit"))
         PrintFormat("SELL LIMIT FAIL: %d %s", trade.ResultRetcode(), trade.ResultComment());
      else
         PrintFormat("metka_ea: SELL LIMIT @ %.2f SL=%.2f TP=%.2f lot=%.2f", price, sl, tp, lot);
   }
   else
   {
      double sl = InpSL > 0 ? NormalizeDouble(bid + InpSL * _Point, _Digits) : 0;
      double tp = InpTP > 0 ? NormalizeDouble(bid - InpTP * _Point, _Digits) : 0;

      if(!trade.Sell(lot, _Symbol, bid, sl, tp, "Metka SELL"))
         PrintFormat("SELL FAIL: %d %s", trade.ResultRetcode(), trade.ResultComment());
      else
         PrintFormat("metka_ea: SELL @ %.2f SL=%.2f TP=%.2f lot=%.2f", bid, sl, tp, lot);
   }
}

//+------------------------------------------------------------------+
void OpenCounterBuy()
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double sl = InpCounterSL > 0 ? NormalizeDouble(ask - InpCounterSL * _Point, _Digits) : 0;
   double tp = InpCounterTP > 0 ? NormalizeDouble(ask + InpCounterTP * _Point, _Digits) : 0;

   double lot = CalcLot(InpCounterSL, InpCounterLot);
   if(!trade.Buy(lot, _Symbol, ask, sl, tp, "Metka COUNTER BUY"))
      PrintFormat("COUNTER BUY FAIL: %d %s", trade.ResultRetcode(), trade.ResultComment());
   else
      PrintFormat("metka_ea: COUNTER BUY @ %.2f SL=%.2f TP=%.2f lot=%.2f", ask, sl, tp, lot);
}

//+------------------------------------------------------------------+
void OpenCounterSell()
{
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl = InpCounterSL > 0 ? NormalizeDouble(bid + InpCounterSL * _Point, _Digits) : 0;
   double tp = InpCounterTP > 0 ? NormalizeDouble(bid - InpCounterTP * _Point, _Digits) : 0;

   double lot = CalcLot(InpCounterSL, InpCounterLot);
   if(!trade.Sell(lot, _Symbol, bid, sl, tp, "Metka COUNTER SELL"))
      PrintFormat("COUNTER SELL FAIL: %d %s", trade.ResultRetcode(), trade.ResultComment());
   else
      PrintFormat("metka_ea: COUNTER SELL @ %.2f SL=%.2f TP=%.2f lot=%.2f", bid, sl, tp, lot);
}

//+------------------------------------------------------------------+
void ManageTrailing()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != g_magic) continue;

      long   type     = PositionGetInteger(POSITION_TYPE);
      double openPr   = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL    = PositionGetDouble(POSITION_SL);
      double curTP    = PositionGetDouble(POSITION_TP);
      ulong  ticket   = PositionGetInteger(POSITION_TICKET);

      double activateDist = InpTrailActivate * _Point;
      double trailDist    = InpTrailStep * _Point;

      if(type == POSITION_TYPE_BUY)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double profit = bid - openPr;

         if(profit >= activateDist)
         {
            double newSL = NormalizeDouble(bid - trailDist, _Digits);
            if(newSL > curSL + _Point)
               trade.PositionModify(ticket, newSL, curTP);
         }
      }
      else if(type == POSITION_TYPE_SELL)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double profit = openPr - ask;

         if(profit >= activateDist)
         {
            double newSL = NormalizeDouble(ask + trailDist, _Digits);
            if(curSL < _Point || newSL < curSL - _Point)
               trade.PositionModify(ticket, newSL, curTP);
         }
      }
   }
}

//+------------------------------------------------------------------+
bool HasOpenPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
void DeletePendingOrders()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if((ulong)OrderGetInteger(ORDER_MAGIC) != g_magic) continue;
      trade.OrderDelete(ticket);
   }
}

//+------------------------------------------------------------------+
