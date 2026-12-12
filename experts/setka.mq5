//+------------------------------------------------------------------+
//|                                                       setka.mq5 |
//|   Сітка: наступний ордер, коли ціна пройшла N пунктів проти попереднього входу |
//+------------------------------------------------------------------+
#property copyright "2026"
#property version   "1.08"
#property description "Лот: початковий×1,×2,×3… Крок у пунктах (+фібо), max, авто-close сесії"

#include <Trade\Trade.mqh>

enum ENUM_SETKA_DIR
{
   SETKA_BUY  = 0,  // BUY
   SETKA_SELL = 1   // SELL
};

input double          InpInitialLot    = 1.0;   // Початковий лот
input int             InpRepeatLots    = 1;     // Повторів кожного лота (2 → 1,1,2,2,3,3…)
input double          InpMaxLot        = 0;     // Макс. лот (0 = без обмеження)
input int             InpTP    = 100;  // Пунктів профіта
input ENUM_SETKA_DIR  InpDirection     = SETKA_BUY;  // Напрямок
input int             InpMaxOrders     = 0;    // Макс. ордерів (0 = без обмеження)
input int             InpStepPoints    = 100;  // Пунктів проти попереднього входу до наступного ордера
input bool            InpFiboGrid          = false; // Фібо-сітка кроку: крок ×Фібоначчі (1,1,2,3,5,8…)
input bool            InpFiboStepByRepeat  = false; // Фібо-крок тримається InpRepeatLots ордерів (1,1,2,2,3,3…)
// Автозакриття сесії поки сховане з параметрів (не input) — логіка лишилась, вимкнена
double                InpProfitLotK    = 0.1;  // Поріг: множник до суми лотів (перший)
double                InpProfitCloseK  = 2.0;  // Поріг: додатковий множник (другий)
bool                  InpAutoClose     = false; // Автозакриття сесії за прибутком (умова вище)
input bool            InpTotalProfitOn = false; // Закриття всіх по сумарному прибутку: вкл/викл
input double          InpTotalProfit   = 2.0;   // Сумарний прибуток для закриття ($)
input int             InpWithdrawDays  = 14;    // [Тест] Знімати прибуток кожні N днів
input double          InpDD_A          = 8.0;   // [Тест] Просадка від старту → -2 (%)
input double          InpDD_B          = 4.0;   // [Тест] Денна просадка від рівня дня → -1 (%)
input ulong           InpMagic         = 202620;     // Magic number

CTrade trade;
ulong  g_session_tickets[];
double g_last_grid_entry_price = 0;

ENUM_SETKA_DIR g_direction = SETKA_BUY;   // runtime напрямок (кнопка перемикає), init з InpDirection
const string BTN_REVERSE = "Setka_BtnReverse";
const string BTN_CLOSE   = "Setka_BtnClose";
const string LBL_DD      = "Setka_LblDD";
const string LBL_DDP     = "Setka_LblDDProfit";

// лічильники макс. просадки за сесію (абс. валюта), скид на рестарті
double   g_equityPeak       = 0;
double   g_maxEquityDD      = 0;   // від піка еквіті
double   g_sessionStart     = 0;   // еквіті на старті сесії (база)
double   g_maxDDProfit      = 0;   // просадка від старту (з урахуванням заробленого)

// [Бектест] емуляція зняття коштів + трекінг просадки для OnTester
bool     g_isTester         = false;
double   g_initialBalance   = 0;
double   g_dailyLevel       = 0;
int      g_lastDayNum       = -1;
datetime g_nextWithdrawTime = 0;
double   g_totalWithdrawn   = 0;
bool     g_breach8          = false;   // просадка > A від старту
bool     g_breach4          = false;   // денна просадка > Б

bool     g_tradeOk          = true;

//+------------------------------------------------------------------+
// Чи можна зараз слати торгові запити: кнопка Algo Trading у терміналі,
// галочка "Дозволити алготрейдинг" у властивостях експерта, дозвіл на рахунку.
// У журнал пишемо лише при зміні стану, а не на кожному тіку. У тестері — завжди так.
bool CheckTradeAllowed()
{
   if(g_isTester) return true;
   bool ok = TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)
          && MQLInfoInteger(MQL_TRADE_ALLOWED)
          && AccountInfoInteger(ACCOUNT_TRADE_EXPERT)
          && AccountInfoInteger(ACCOUNT_TRADE_ALLOWED);
   if(ok != g_tradeOk)
   {
      g_tradeOk = ok;
      Print(ok ? "setka: алготрейдинг дозволено — працюю"
               : "setka: алготрейдинг вимкнено — запитів не шлю");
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
bool SetkaDirectionOk(const long pos_type)
{
   if(g_direction == SETKA_BUY && pos_type == POSITION_TYPE_BUY)  return true;
   if(g_direction == SETKA_SELL && pos_type == POSITION_TYPE_SELL) return true;
   return false;
}

//+------------------------------------------------------------------+
void CollectSetkaTickets(ulong &tickets[])
{
   ArrayResize(tickets, 0);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(!SetkaDirectionOk(type)) continue;
      int n = ArraySize(tickets);
      ArrayResize(tickets, n + 1);
      tickets[n] = PositionGetTicket(i);
   }
}

//+------------------------------------------------------------------+
bool ULongArrayContains(const ulong &arr[], const ulong v)
{
   for(int i = 0; i < ArraySize(arr); i++)
      if(arr[i] == v) return true;
   return false;
}

//+------------------------------------------------------------------+
void RegisterNewSessionTickets(const ulong &before[], const ulong &after[])
{
   for(int i = 0; i < ArraySize(after); i++)
   {
      if(ULongArrayContains(before, after[i])) continue;
      if(ULongArrayContains(g_session_tickets, after[i])) continue;
      int n = ArraySize(g_session_tickets);
      ArrayResize(g_session_tickets, n + 1);
      g_session_tickets[n] = after[i];
   }
}

//+------------------------------------------------------------------+
void PruneSessionTickets()
{
   for(int i = ArraySize(g_session_tickets) - 1; i >= 0; i--)
   {
      if(!PositionSelectByTicket(g_session_tickets[i]))
      {
         int last = ArraySize(g_session_tickets) - 1;
         g_session_tickets[i] = g_session_tickets[last];
         ArrayResize(g_session_tickets, last);
      }
   }
}

//+------------------------------------------------------------------+
int CountPositionsForSetka()
{
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetSymbol(i) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(SetkaDirectionOk(type)) c++;
   }
   return c;
}

//+------------------------------------------------------------------+
void SyncLastEntryFromPositions()
{
   int n = CountPositionsForSetka();
   if(n == 0)
   {
      g_last_grid_entry_price = 0;
      return;
   }

   long   best_ms    = -1;
   ulong  best_ticket = 0;
   double best_open   = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetSymbol(i) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(!SetkaDirectionOk(type)) continue;

      if(!PositionSelectByTicket(ticket)) continue;

      long tmsc = (long)PositionGetInteger(POSITION_TIME_MSC);
      if(tmsc == 0)
         tmsc = (long)PositionGetInteger(POSITION_TIME) * 1000;

      if(tmsc > best_ms || (tmsc == best_ms && ticket > best_ticket))
      {
         best_ms     = tmsc;
         best_ticket = ticket;
         best_open   = PositionGetDouble(POSITION_PRICE_OPEN);
      }
   }
   g_last_grid_entry_price = best_open;
}

//+------------------------------------------------------------------+
void CloseAllSessionPositions()
{
   for(int i = ArraySize(g_session_tickets) - 1; i >= 0; i--)
   {
      ulong t = g_session_tickets[i];
      if(!PositionSelectByTicket(t)) continue;
      if(!trade.PositionClose(t))
         PrintFormat("setka: PositionClose fail ticket=%s %d %s", IntegerToString((long)t),
                     trade.ResultRetcode(), trade.ResultComment());
   }
   ArrayResize(g_session_tickets, 0);
   SyncLastEntryFromPositions();
   Print("setka: усі позиції сесії закрито (ціль по прибутку)");
}

//+------------------------------------------------------------------+
void CheckSessionProfitAndClose()
{
   if(!InpAutoClose)
      return;

   PruneSessionTickets();
   int n = ArraySize(g_session_tickets);
   if(n == 0) return;

   double sum_lots   = 0;
   double sum_profit = 0;

   for(int i = 0; i < n; i++)
   {
      ulong t = g_session_tickets[i];
      if(!PositionSelectByTicket(t)) continue;
      sum_lots   += PositionGetDouble(POSITION_VOLUME);
      sum_profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }

   if(sum_lots <= 0) return;

   double target = sum_lots * InpProfitLotK * InpProfitCloseK;
   if(sum_profit >= target)
   {
      PrintFormat("setka: close session: profit=%.2f ≥ target=%.2f (lots sum=%.2f, k1=%.4f k2=%.4f)",
                  sum_profit, target, sum_lots, InpProfitLotK, InpProfitCloseK);
      CloseAllSessionPositions();
   }
}

//+------------------------------------------------------------------+
// Закриває ВСІ позиції експерта, коли сумарний плаваючий профіт ≥ поріг.
void CheckTotalProfitAndClose()
{
   if(!InpTotalProfitOn)
      return;

   double sum_profit = 0;
   int    cnt = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      sum_profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      cnt++;
   }

   if(cnt == 0)
      return;

   if(sum_profit >= InpTotalProfit)
   {
      PrintFormat("setka: TOTAL PROFIT close — profit=%.2f >= %.2f (%d поз.)",
                  sum_profit, InpTotalProfit, cnt);
      CloseAllExpertPositions();
   }
}

//+------------------------------------------------------------------+
int VolumeDecimalsFromStep(const double step)
{
   if(step <= 0.0)
      return 2;
   int    d = 0;
   double r = step;
   while(r < 1.0 - 1e-12 && d < 8)
   {
      r *= 10.0;
      d++;
   }
   return d;
}

//+------------------------------------------------------------------+
double LotForNextOrder()
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   int    n    = CountPositionsForSetka();

   // Множник з повторами: R=1 →1,2,3..  R=2 →1,1,2,2..  R=3 →1,1,1,2,2,2..
   int    rep  = InpRepeatLots < 1 ? 1 : InpRepeatLots;
   int    mult = (n / rep) + 1;
   double vol  = InpInitialLot * (double)mult;

   // Стеля лота (лише якщо > 0): далі лот не росте
   if(InpMaxLot > 0.0 && vol > InpMaxLot)
      vol = InpMaxLot;

   vol = MathMax(vol, vmin);
   vol = MathMin(vol, vmax);
   vol = MathFloor(vol / step) * step;
   if(vol < vmin) vol = vmin;
   int dig = VolumeDecimalsFromStep(step);
   return NormalizeDouble(vol, dig);
}

//+------------------------------------------------------------------+
void OpenSetkaOrder()
{
   int openCount = CountPositionsForSetka();
   if(InpMaxOrders > 0 && openCount >= InpMaxOrders)
      return;

   ulong before[];
   CollectSetkaTickets(before);

   double vol = LotForNextOrder();
   double sl  = 0.0;

   bool ok = false;
   if(g_direction == SETKA_BUY)
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double tp = ask + InpTP * _Point;
      ok = trade.Buy(vol, _Symbol, ask, sl, tp, "setka");
   }
   else
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double tp = bid - InpTP * _Point;
      ok = trade.Sell(vol, _Symbol, bid, sl, tp, "setka");
   }

   if(!ok)
      PrintFormat("setka: FAIL %d %s lot=%.2f", trade.ResultRetcode(), trade.ResultComment(), vol);
   else
   {
      ulong after[];
      CollectSetkaTickets(after);
      RegisterNewSessionTickets(before, after);
      SyncLastEntryFromPositions();
      PrintFormat("setka: OK lot=%.2f (#%d) dir=%s сесія=%d last=%.5f",
                  vol, CountPositionsForSetka(),
                  g_direction == SETKA_BUY ? "BUY" : "SELL",
                  ArraySize(g_session_tickets),
                  g_last_grid_entry_price);
   }
}

//+------------------------------------------------------------------+
// k-те число Фібоначчі (1-based): 1,1,2,3,5,8,13,21…
double FibAt(const int k)
{
   if(k <= 2) return 1.0;
   double a = 1.0, b = 1.0, c = 1.0;
   for(int i = 3; i <= k; i++) { c = a + b; a = b; b = c; }
   return c;
}

//+------------------------------------------------------------------+
// Множник фібо-кроку, коли вже відкрито cnt позицій (cnt >= 1):
//   звичайно            → 1,1,2,3,5,8…  (фібо щоордера)
//   InpFiboStepByRepeat → кожне число тримається InpRepeatLots кроків (rep=2: 1,1,2,2,3,3,5,5…)
double FiboStepMult(const int cnt)
{
   int idx;
   if(InpFiboStepByRepeat)
   {
      int rep = InpRepeatLots < 1 ? 1 : InpRepeatLots;
      idx = (cnt - 1) / rep + 2;
   }
   else
      idx = cnt;
   return FibAt(idx);
}

//+------------------------------------------------------------------+
void TryOpenNextByPriceStep()
{
   SyncLastEntryFromPositions();

   int cnt = CountPositionsForSetka();
   if(InpMaxOrders > 0 && cnt >= InpMaxOrders)
      return;

   if(cnt == 0)
   {
      OpenSetkaOrder();
      return;
   }

   int    nPts = InpStepPoints < 1 ? 1 : InpStepPoints;
   double mult = InpFiboGrid ? FiboStepMult(cnt) : 1.0;
   double dist = (double)nPts * mult * _Point;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   // Порівнюємо з тією ж ціною, за якою відкривається ордер (BUY — ask, SELL — bid).
   // Інакше при спреді, ширшому за крок (01:00, новини), ордер відкривається на кожному тіку.
   if(g_direction == SETKA_BUY)
   {
      if(ask > g_last_grid_entry_price - dist)
         return;
   }
   else
   {
      if(bid < g_last_grid_entry_price + dist)
         return;
   }

   OpenSetkaOrder();
}

//+------------------------------------------------------------------+
void CreateButton(const string name, int xDist, int yDist, int xSize, int ySize)
{
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_BUTTON, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_LOWER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, xDist);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, yDist);
   ObjectSetInteger(0, name, OBJPROP_XSIZE, xSize);
   ObjectSetInteger(0, name, OBJPROP_YSIZE, ySize);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clrWhite);
   ObjectSetString(0, name,  OBJPROP_FONT, "Arial Bold");
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
   ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, clrBlack);
   ObjectSetInteger(0, name, OBJPROP_BACK, false);
   ObjectSetInteger(0, name, OBJPROP_STATE, false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
void UpdateButtons()
{
   // напис інвертовано: при сітці BUY кнопка показує SELL і навпаки
   bool isBuy = (g_direction == SETKA_BUY);
   ObjectSetString(0, BTN_REVERSE, OBJPROP_TEXT, isBuy ? "SELL" : "BUY");
   ObjectSetInteger(0, BTN_REVERSE, OBJPROP_BGCOLOR, isBuy ? clrOrangeRed : clrDodgerBlue);

   ObjectSetString(0, BTN_CLOSE, OBJPROP_TEXT, "CLOSE");
   ObjectSetInteger(0, BTN_CLOSE, OBJPROP_BGCOLOR, clrFireBrick);
   ChartRedraw(0);
}

//+------------------------------------------------------------------+
void CreateLbl(const string name, int y, color clr)
{
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_LOWER);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT_LOWER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, 10);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetString(0, name,  OBJPROP_FONT, "Arial Bold");
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
void CreateDDLabel()
{
   CreateLbl(LBL_DD,  51, clrRed);
   CreateLbl(LBL_DDP, 66, clrRed);
}

//+------------------------------------------------------------------+
void UpdateDDLabel()
{
   string cur = AccountInfoString(ACCOUNT_CURRENCY);
   ObjectSetString(0, LBL_DD,  OBJPROP_TEXT,
      StringFormat("Max DD: %.2f %s", g_maxEquityDD, cur));
   ObjectSetString(0, LBL_DDP, OBJPROP_TEXT,
      StringFormat("Max DD profit: %.2f %s", g_maxDDProfit, cur));
}

//+------------------------------------------------------------------+
// Макс. просадка за сесію: dd — від піка еквіті; ddp — від старту сесії
// (з урахуванням заробленого). Обидві в абс. валюті.
void UpdateEquityDD()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq > g_equityPeak)
      g_equityPeak = eq;

   double dd  = g_equityPeak  - eq;   // від піка
   double ddp = g_sessionStart - eq;  // від старту (прибуток амортизує)

   bool changed = false;
   if(dd  > g_maxEquityDD) { g_maxEquityDD = dd;  changed = true; }
   if(ddp > g_maxDDProfit) { g_maxDDProfit = ddp; changed = true; }
   if(changed)
   {
      UpdateDDLabel();
      ChartRedraw(0);
   }
}

//+------------------------------------------------------------------+
// Закриває ВСІ позиції цього експерта (magic+symbol), будь-який напрямок.
void CloseAllExpertPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(!trade.PositionClose(ticket))
         PrintFormat("setka: CLOSE ALL fail ticket=%s %d %s",
                     IntegerToString((long)ticket), trade.ResultRetcode(), trade.ResultComment());
   }
   ArrayResize(g_session_tickets, 0);
   g_last_grid_entry_price = 0;
}

//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam,
                  const double &dparam, const string &sparam)
{
   if(id != CHARTEVENT_OBJECT_CLICK)
      return;

   if(sparam == BTN_REVERSE)
   {
      // Варіант 3: старі позиції лишаються, нові ордери — у зворотний бік.
      g_direction = (g_direction == SETKA_BUY) ? SETKA_SELL : SETKA_BUY;
      PrintFormat("setka: напрямок змінено -> %s", (g_direction == SETKA_BUY ? "BUY" : "SELL"));
      ObjectSetInteger(0, BTN_REVERSE, OBJPROP_STATE, false);
      UpdateButtons();
   }
   else if(sparam == BTN_CLOSE)
   {
      CloseAllExpertPositions();
      Print("setka: CLOSE ALL — усі позиції експерта закрито");
      ObjectSetInteger(0, BTN_CLOSE, OBJPROP_STATE, false);
   }
}

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(20);
   trade.SetTypeFilling(DetectFilling());

   g_direction = InpDirection;

   g_isTester         = (bool)MQLInfoInteger(MQL_TESTER);
   g_initialBalance   = AccountInfoDouble(ACCOUNT_BALANCE);
   g_dailyLevel       = g_initialBalance;
   g_lastDayNum       = -1;
   g_nextWithdrawTime = 0;
   g_totalWithdrawn   = 0;
   g_breach8          = false;
   g_breach4          = false;

   g_equityPeak       = AccountInfoDouble(ACCOUNT_EQUITY);
   g_maxEquityDD      = 0;
   g_sessionStart     = AccountInfoDouble(ACCOUNT_EQUITY);
   g_maxDDProfit      = 0;

   CreateButton(BTN_REVERSE, 10, 30, 66, 19);
   CreateButton(BTN_CLOSE,   81, 30, 66, 19);
   CreateDDLabel();
   UpdateButtons();
   UpdateDDLabel();

   ArrayResize(g_session_tickets, 0);
   SyncLastEntryFromPositions();

   Print("setka: крок ", (InpStepPoints < 1 ? 1 : InpStepPoints), " пунктів проти останнього входу, lot0=",
         InpInitialLot, ", repeat=", (InpRepeatLots < 1 ? 1 : InpRepeatLots),
         ", maxlot=", (InpMaxLot > 0 ? DoubleToString(InpMaxLot, 2) : "∞"),
         ", dir=", (g_direction == SETKA_BUY ? "BUY" : "SELL"),
         ", max=", (InpMaxOrders > 0 ? IntegerToString(InpMaxOrders) : "∞"),
         ", автозакриття=", (InpAutoClose ? "увімкн." : "вимкн."),
         (InpAutoClose ? ", close if profit ≥ sum(lots)×" + DoubleToString(InpProfitLotK, 4) + "×" + DoubleToString(InpProfitCloseK, 4) : ""));

   if(InpFiboGrid)
      Print("setka: ФІБО-сітка кроку увімкнена — ",
            (InpFiboStepByRepeat ? "крок тримається InpRepeatLots ордерів (1,1,2,2,3,3…)" : "фібо щоордера (1,1,2,3,5,8…)"));

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   ObjectDelete(0, BTN_REVERSE);
   ObjectDelete(0, BTN_CLOSE);
   ObjectDelete(0, LBL_DD);
   ObjectDelete(0, LBL_DDP);
}

//+------------------------------------------------------------------+
// [Бектест] Зняття прибутку кожні N днів (до початкового рівня) +
// трекінг просадки для OnTester. Працює ЛИШЕ в тестері.
void TesterEmulation()
{
   if(!g_isTester)
      return;

   datetime now = TimeCurrent();
   double   eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   double   bal = AccountInfoDouble(ACCOUNT_BALANCE);

   if(g_initialBalance <= 0.0)
      g_initialBalance = bal;
   if(g_nextWithdrawTime == 0)
      g_nextWithdrawTime = now + (long)InpWithdrawDays * 86400;

   // новий день → денний рівень (еквіті на старті дня)
   int dayNum = (int)(now / 86400);
   if(dayNum != g_lastDayNum)
   {
      g_lastDayNum = dayNum;
      g_dailyLevel = eq;
   }

   // a) просадка від початкового балансу → прапор -2
   if(eq < g_initialBalance * (1.0 - InpDD_A / 100.0))
      g_breach8 = true;

   // b) денна просадка від рівня дня → прапор -1
   if(g_dailyLevel > 0.0 && eq < g_dailyLevel * (1.0 - InpDD_B / 100.0))
      g_breach4 = true;

   // зняття прибутку кожні N днів — до початкового рівня
   if(now >= g_nextWithdrawTime)
   {
      double amt = bal - g_initialBalance;
      if(amt > 0.0 && TesterWithdrawal(amt))
         g_totalWithdrawn += amt;
      g_nextWithdrawTime += (long)InpWithdrawDays * 86400;
   }
}

//+------------------------------------------------------------------+
double OnTester()
{
   double result;
   if(g_breach8)
      result = -2.0;
   else if(g_breach4)
      result = -1.0;
   else
      result = g_totalWithdrawn;

   PrintFormat("setka OnTester: result=%.2f (breach8=%d breach4=%d withdrawn=%.2f)",
               result, (int)g_breach8, (int)g_breach4, g_totalWithdrawn);
   return result;
}

//+------------------------------------------------------------------+
void OnTick()
{
   UpdateEquityDD();
   TesterEmulation();
   if(!CheckTradeAllowed()) return;
   CheckSessionProfitAndClose();
   CheckTotalProfitAndClose();
   TryOpenNextByPriceStep();
}

//+------------------------------------------------------------------+
