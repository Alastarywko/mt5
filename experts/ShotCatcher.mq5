//+------------------------------------------------------------------+
//|                                                 ShotCatcher.mq5  |
//|           Двигает Buy Stop и Sell Stop за ценой                    |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "2.00"
#property description "Trailing Buy Stop + Sell Stop orders"

#include <Trade\Trade.mqh>

input double InpLotSize    = 5.0;    // Лот
input int    InpOffset     = 400;    // Відступ від ціни (пунктів)
input int    InpSL         = 5000;    // Stop Loss (пунктів)
input int    InpTP         = 2000;      // Take Profit (пунктів, 0 = без)
input int    InpInterval   = 1;      // Інтервал оновлення (секунд)
input bool   InpTrailing   = false;  // Трейлінг стоп: вкл/викл
input int    InpTrailAct   = 100;    // Трейлінг: активація (пунктів прибутку)
input int    InpTrailStep  = 50;     // Трейлінг: крок (пунктів)

// Magic = час додавання на графік (секунди). Зберігається в глобальній змінній
// терміналу під ID графіка: переживає перезапуск терміналу і зміну таймфрейму,
// а кожна копія на іншому графіку має свій номер і не чіпає чужих угод.
const string GV_PREFIX = "ShotCatcher.";

// Мін. зсув для переставляння ордера/стопа (пунктів). Порядку спреду XAUUSD (~16):
// дрібніші зсуви не варті запиту до сервера, а точність відступу 400 ± 20 достатня.
const int MIN_MOVE_POINTS = 20;

CTrade trade;
ulong  g_magic      = 0;
ulong  g_buyTicket  = 0;
ulong  g_sellTicket = 0;
long   g_lastTickMsc = 0;
bool   g_tradeOk     = true;
bool   g_pickedUp    = false;

//+------------------------------------------------------------------+
// Чи можна зараз слати торгові запити: кнопка Algo Trading у терміналі,
// галочка "Дозволити алготрейдинг" у властивостях експерта, дозвіл на рахунку.
// У журнал пишемо лише при зміні стану, а не на кожному тіку. У тестері — завжди так.
bool CheckTradeAllowed()
{
   if(MQLInfoInteger(MQL_TESTER)) return true;
   bool ok = TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)
          && MQLInfoInteger(MQL_TRADE_ALLOWED)
          && AccountInfoInteger(ACCOUNT_TRADE_EXPERT)
          && AccountInfoInteger(ACCOUNT_TRADE_ALLOWED);
   if(ok != g_tradeOk)
   {
      g_tradeOk = ok;
      Print(ok ? "ShotCatcher: алготрейдинг дозволено — працюю"
               : "ShotCatcher: алготрейдинг вимкнено — запитів не шлю");
   }
   return ok;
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
string MagicGVName() { return GV_PREFIX + IntegerToString(ChartID()); }

// Чи зайнятий номер іншою копією ShotCatcher
bool MagicTaken(ulong magic)
{
   for(int i = GlobalVariablesTotal() - 1; i >= 0; i--)
   {
      string n = GlobalVariableName(i);
      if(StringFind(n, GV_PREFIX) == 0 && (ulong)GlobalVariableGet(n) == magic) return true;
   }
   return false;
}

// Свій номер графіка, а якщо його ще нема — час додавання (+1, якщо секунда вже зайнята)
ulong LoadOrCreateMagic()
{
   string name = MagicGVName();
   if(GlobalVariableCheck(name)) return (ulong)GlobalVariableGet(name);
   ulong magic = (ulong)TimeLocal();
   while(MagicTaken(magic)) magic++;
   GlobalVariableSet(name, (double)magic);
   return magic;
}

//+------------------------------------------------------------------+
// Після перезапуску терміналу g_buyTicket/g_sellTicket порожні. Підхоплюємо свої
// відкладені ордери за magic, інакше поставили б нову пару, а стара висіла б на старих цінах.
void PickUpOrders()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if((ulong)OrderGetInteger(ORDER_MAGIC) != g_magic) continue;
      long type = OrderGetInteger(ORDER_TYPE);
      if(type == ORDER_TYPE_BUY_STOP  && g_buyTicket  == 0) g_buyTicket  = ticket;
      if(type == ORDER_TYPE_SELL_STOP && g_sellTicket == 0) g_sellTicket = ticket;
   }
   if(g_buyTicket > 0 || g_sellTicket > 0)
      Print("ShotCatcher: підхопив свої ордери buy #", g_buyTicket, " sell #", g_sellTicket);
}

//+------------------------------------------------------------------+
int OnInit()
{
   g_magic = LoadOrCreateMagic();
   trade.SetExpertMagicNumber(g_magic);
   trade.SetDeviationInPoints(20);
   trade.SetTypeFilling(DetectFilling());
   EventSetTimer(InpInterval);
   Print("ShotCatcher: started, magic=", g_magic, " offset=", InpOffset, " SL=", InpSL, " lot=", InpLotSize, " interval=", InpInterval, "s");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   // експерта прибрали з графіка або закрили графік — номер звільняємо;
   // при закритті терміналу, зміні таймфрейму чи параметрів — лишаємо
   if(reason == REASON_REMOVE || reason == REASON_CHARTCLOSE || reason == REASON_TEMPLATE)
      GlobalVariableDel(MagicGVName());
}

//+------------------------------------------------------------------+
void OnTimer()
{
   if(!CheckTradeAllowed()) return;

   // список ордерів приходить із сервера після підключення: до того своїх не знайдемо.
   // Ставити/рухати починаємо з наступного спрацювання таймера.
   if(!g_pickedUp)
   {
      if(!MQLInfoInteger(MQL_TESTER) && !TerminalInfoInteger(TERMINAL_CONNECTED)) return;
      PickUpOrders();
      g_pickedUp = true;
      return;
   }

   // нових тиків не було (ринок закритий, пауза) — ціна та сама, запити не шлемо
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick) || tick.time_msc == g_lastTickMsc) return;
   g_lastTickMsc = tick.time_msc;

   double ask = tick.ask;
   double bid = tick.bid;
   double point = _Point;
   double minMove = MIN_MOVE_POINTS * point;
   int digits = _Digits;

   double buyPrice  = NormalizeDouble(ask + InpOffset * point, digits);
   double sellPrice = NormalizeDouble(bid - InpOffset * point, digits);

   double buySL  = InpSL > 0 ? NormalizeDouble(buyPrice - InpSL * point, digits) : 0;
   double sellSL = InpSL > 0 ? NormalizeDouble(sellPrice + InpSL * point, digits) : 0;
   double buyTP  = InpTP > 0 ? NormalizeDouble(buyPrice + InpTP * point, digits) : 0;
   double sellTP = InpTP > 0 ? NormalizeDouble(sellPrice - InpTP * point, digits) : 0;

   bool buyExists  = (g_buyTicket > 0 && OrderSelect(g_buyTicket) && OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_BUY_STOP);
   bool sellExists = (g_sellTicket > 0 && OrderSelect(g_sellTicket) && OrderGetInteger(ORDER_TYPE) == ORDER_TYPE_SELL_STOP);

   if(!buyExists && g_buyTicket > 0)
   {
      if(sellExists) trade.OrderDelete(g_sellTicket);
      g_buyTicket = 0;
      g_sellTicket = 0;
   }
   if(!sellExists && g_sellTicket > 0)
   {
      if(g_buyTicket > 0 && OrderSelect(g_buyTicket)) trade.OrderDelete(g_buyTicket);
      g_buyTicket = 0;
      g_sellTicket = 0;
   }

   if(g_buyTicket > 0 && OrderSelect(g_buyTicket))
   {
      if(MathAbs(OrderGetDouble(ORDER_PRICE_OPEN) - buyPrice) >= minMove)
         trade.OrderModify(g_buyTicket, buyPrice, buySL, buyTP, 0, 0);
   }
   else
   {
      if(trade.BuyStop(InpLotSize, buyPrice, _Symbol, buySL, buyTP, 0, 0, "Shot BuyStop"))
         g_buyTicket = trade.ResultOrder();
   }

   if(g_sellTicket > 0 && OrderSelect(g_sellTicket))
   {
      if(MathAbs(OrderGetDouble(ORDER_PRICE_OPEN) - sellPrice) >= minMove)
         trade.OrderModify(g_sellTicket, sellPrice, sellSL, sellTP, 0, 0);
   }
   else
   {
      if(trade.SellStop(InpLotSize, sellPrice, _Symbol, sellSL, sellTP, 0, 0, "Shot SellStop"))
         g_sellTicket = trade.ResultOrder();
   }
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(InpTrailing && CheckTradeAllowed())
      ManageTrailing();
}

//+------------------------------------------------------------------+
void ManageTrailing()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != g_magic) continue;

      long   type   = PositionGetInteger(POSITION_TYPE);
      double openPr = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL  = PositionGetDouble(POSITION_SL);
      double curTP  = PositionGetDouble(POSITION_TP);
      ulong  ticket = PositionGetInteger(POSITION_TICKET);
      double actDist = InpTrailAct * _Point;
      double step    = InpTrailStep * _Point;

      if(type == POSITION_TYPE_BUY)
      {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(bid - openPr >= actDist)
         {
            double newSL = NormalizeDouble(bid - step, _Digits);
            if(newSL >= curSL + MIN_MOVE_POINTS * _Point)
               trade.PositionModify(ticket, newSL, curTP);
         }
      }
      else if(type == POSITION_TYPE_SELL)
      {
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         if(openPr - ask >= actDist)
         {
            double newSL = NormalizeDouble(ask + step, _Digits);
            if(curSL < _Point || newSL <= curSL - MIN_MOVE_POINTS * _Point)
               trade.PositionModify(ticket, newSL, curTP);
         }
      }
   }
}
//+------------------------------------------------------------------+
