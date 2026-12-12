//+------------------------------------------------------------------+
//|                                                        Spike.mq5 |
//|   Резкие движения: цена за заданное время (по умолчанию 30 мин)  |
//|   прошла заданный ход (по умолчанию 2500 пунктов).               |
//|   Шпилька (рывок и откат) и резкий тренд (рывок без отката)      |
//|   начинаются одинаково - с быстрого хода, его и ловим.           |
//|   Стрелка смотрит против рывка: после падения ⇧, после роста ⇩   |
//|   (контурные стрелки Wingdings 241/242 - не как сплошные 233/234 |
//|   в metka). Шпилька даёт две стрелки: туда и обратно.            |
//|   Один ход - одна стрелка; следующая в ту же сторону только      |
//|   от экстремума, который появился после прошлой стрелки.         |
//|   InpAfterTurn: стрелка ставится не на рывке, а когда после него |
//|   закрытие бара отошло от дна/вершины на InpTurnPts - на том     |
//|   баре, где разворот подтвердился (на дне её рисовать нельзя:    |
//|   дно становится известно только задним числом).                 |
//|   Не перерисовывается: рывок считается от прошлых баров до       |
//|   текущей цены и внутри бара только растёт; разворот, RSI и      |
//|   InpOnClose - только по закрытым барам.                         |
//|   RSI-фильтр - как в otlet.mq5, поверх рывка (&&): ⇧ только при  |
//|   RSI ниже порога Б, ⇩ только выше порога A.                     |
//|   Самостоятельный индикатор. От metka.mq5 не зависит никак.      |
//+------------------------------------------------------------------+
#property copyright   "2026"
#property version     "1.60"
#property description "Стрелка против рывка, когда цена за заданное число минут прошла заданный ход в пунктах. Лучше всего на M1."
#property indicator_chart_window
#property indicator_buffers 7
#property indicator_plots   1

#property indicator_label1  "Ход, пт"
#property indicator_type1   DRAW_NONE

//===============================================================
// ПАРАМЕТРЫ
//===============================================================
input int  InpMovePts   = 2500;  // Ход, пунктов (золото: 2500 = 25.00)
input bool InpAlert     = false; // Алерт в терминале
input int  InpWindowMin = 30;    // За сколько минут
input bool InpOnClose   = false; // Стрелка только по закрытию бара
input bool   InpRSIEnabled    = false; // RSI-фильтр: вкл/выкл
input int    InpRSIPeriod     = 14;    // RSI: период (по Close)
input double InpRSIMixA       = 70.0;  // Порог A - ⇩ (продажа), если RSI выше
input double InpRSIMixB       = 30.0;  // Порог Б - ⇧ (покупка), если RSI ниже
input bool   InpAfterTurn     = true;  // Стрелка только после разворота
input int    InpTurnPts       = 300;   // Разворот: отход закрытия от дна/вершины, пунктов

//===============================================================
// КОНСТАНТЫ
//===============================================================
const int    ARROW_UP   = 241;           // ⇧ после падения (Wingdings, контурная)
const int    ARROW_DN   = 242;           // ⇩ после роста
const int    ARROW_SIZE = 3;             // Размер стрелки (1-5)
const color  CLR_UP     = clrLimeGreen;  // ⇧ после падения
const color  CLR_DN     = clrRed;        // ⇩ после роста
const string PREFIX     = "Spike_";      // Имена объектов-стрелок
const int    TURN_WAIT_MIN = 120;        // Разворота ждём не дольше стольких минут после рывка

double BufPts[];                         // ход рывка, пт (+ рост, - падение) - в окне данных
double BufLastUp[], BufLastDn[];         // время последнего рывка каждой стороны
double BufWaitUpT[], BufWaitUpX[];       // ожидание разворота после роста: время рывка (0 - не ждём) и вершина
double BufWaitDnT[], BufWaitDnX[];       // то же после падения: время и дно
bool   g_comment = false;
int    hRSI      = INVALID_HANDLE;

//+------------------------------------------------------------------+
int OnInit()
{
   SetIndexBuffer(0, BufPts,     INDICATOR_DATA);
   SetIndexBuffer(1, BufLastUp,  INDICATOR_CALCULATIONS);
   SetIndexBuffer(2, BufLastDn,  INDICATOR_CALCULATIONS);
   SetIndexBuffer(3, BufWaitUpT, INDICATOR_CALCULATIONS);
   SetIndexBuffer(4, BufWaitUpX, INDICATOR_CALCULATIONS);
   SetIndexBuffer(5, BufWaitDnT, INDICATOR_CALCULATIONS);
   SetIndexBuffer(6, BufWaitDnX, INDICATOR_CALCULATIONS);
   PlotIndexSetDouble(0, PLOT_EMPTY_VALUE, EMPTY_VALUE);

   if(InpMovePts <= 0 || InpWindowMin <= 0 || (InpAfterTurn && InpTurnPts <= 0))
   {
      Print("Spike: ход, минуты и разворот должны быть больше 0");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpRSIEnabled)
   {
      hRSI = iRSI(_Symbol, _Period, MathMax(2, InpRSIPeriod), PRICE_CLOSE);
      if(hRSI == INVALID_HANDLE)
      {
         Print("Spike: не создан RSI");
         return INIT_FAILED;
      }
   }
   IndicatorSetString(INDICATOR_SHORTNAME, StringFormat("Spike %d пт / %d мин", InpMovePts, InpWindowMin));

   // Бар длиннее окна - ход за окно на нём не виден
   if(PeriodSeconds() > InpWindowMin * 60)
   {
      Comment(StringFormat("Spike: таймфрейм должен быть не старше %d мин (на M1 точнее всего)", InpWindowMin));
      g_comment = true;
   }
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, PREFIX);
   if(g_comment) Comment("");
   if(hRSI != INVALID_HANDLE) IndicatorRelease(hRSI);
}

//+------------------------------------------------------------------+
int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
   const int ps  = PeriodSeconds();
   const int win = InpWindowMin * 60;
   const int start = (prev_calculated > 0) ? prev_calculated - 1 : 0;

   // RSI нужен с бара start; пока он не досчитан - ждём следующего тика
   double rsi[];
   if(InpRSIEnabled)
   {
      if(BarsCalculated(hRSI) < rates_total) return prev_calculated;
      const int need = rates_total - start;
      if(CopyBuffer(hRSI, 0, 0, need, rsi) != need) return prev_calculated;   // rsi[k] - это бар start + k
   }
   // RSI и разворот смотрят на закрытие бара, а оно у текущего бара меняется каждый тик -
   // поэтому с ними считаем только закрытые бары
   const bool onClose = InpOnClose || InpRSIEnabled || InpAfterTurn;

   if(start == 0) ObjectsDeleteAll(0, PREFIX);

   for(int i = start; i < rates_total; i++)
   {
      // Состояние тянется с прошлого бара
      const bool first = (i == 0);
      BufLastUp[i]  = first ? 0 : BufLastUp[i - 1];
      BufLastDn[i]  = first ? 0 : BufLastDn[i - 1];
      BufWaitUpT[i] = first ? 0 : BufWaitUpT[i - 1];
      BufWaitUpX[i] = first ? 0 : BufWaitUpX[i - 1];
      BufWaitDnT[i] = first ? 0 : BufWaitDnT[i - 1];
      BufWaitDnX[i] = first ? 0 : BufWaitDnX[i - 1];
      BufPts[i]     = EMPTY_VALUE;
      if(start > 0)
      {
         ObjectDelete(0, ObjName(time[i], +1));
         ObjectDelete(0, ObjName(time[i], -1));
      }
      if(ps > win) continue;
      // По закрытию: формирующийся бар не считаем, его посчитает первый тик следующего
      if(onClose && i == rates_total - 1) continue;

      const bool live = prev_calculated > 0 && i == (onClose ? rates_total - 2 : rates_total - 1);

      // Окно - прошлые бары, которые вместе с текущим лежат в последних InpWindowMin минутах.
      // По времени, а не по счёту баров: разрыв сессии ходом не считается.
      // Экстремум ищем только в прошлых барах: внутри бара порядок High и Low неизвестен.
      const datetime from = time[i] + ps - win;
      int ih = -1, il = -1;
      for(int j = i - 1; j >= 0 && time[j] >= from; j--)
      {
         if(ih < 0 || high[j] > high[ih]) ih = j;
         if(il < 0 || low[j]  < low[il])  il = j;
      }

      // RSI-фильтр как в otlet: ⇧ (покупка) - RSI ниже Б, ⇩ (продажа) - выше A
      bool rsiBuy = true, rsiSell = true;
      if(InpRSIEnabled)
      {
         const double r  = rsi[i - start];
         const bool   ok = MathIsValidNumber(r) && r != EMPTY_VALUE;
         rsiBuy  = ok && r < InpRSIMixB;
         rsiSell = ok && r > InpRSIMixA;
      }

      // Рост: от минимума окна до High текущего бара
      if(il >= 0)
      {
         const double move = (high[i] - low[il]) / _Point;
         if(rsiSell && move >= InpMovePts && time[il] > (datetime)BufLastUp[i])
         {
            BufLastUp[i] = (double)time[i];
            BufPts[i]    = MathRound(move);
            if(InpAfterTurn)
            {
               if(BufWaitUpT[i] == 0) BufWaitUpX[i] = high[i];
               BufWaitUpT[i] = (double)time[i];          // новый рывок продлевает ожидание
            }
            else
               Show(time[i], +1, high[i], MoveTip(+1, move, (int)(time[i] - time[il]) + ps), live);
         }
      }

      // Падение: от максимума окна до Low текущего бара
      if(ih >= 0)
      {
         const double move = (high[ih] - low[i]) / _Point;
         if(rsiBuy && move >= InpMovePts && time[ih] > (datetime)BufLastDn[i])
         {
            BufLastDn[i] = (double)time[i];
            if(BufPts[i] == EMPTY_VALUE || move > BufPts[i]) BufPts[i] = -MathRound(move);
            if(InpAfterTurn)
            {
               if(BufWaitDnT[i] == 0) BufWaitDnX[i] = low[i];
               BufWaitDnT[i] = (double)time[i];
            }
            else
               Show(time[i], -1, low[i], MoveTip(-1, move, (int)(time[i] - time[ih]) + ps), live);
         }
      }

      // Разворот: закрытие бара отошло от вершины/дна ожидания на InpTurnPts.
      // Close - последняя цена бара, поэтому High/Low этого же бара были раньше него.
      if(!InpAfterTurn) continue;
      const double turn = InpTurnPts * _Point;
      if(BufWaitUpT[i] > 0)
      {
         BufWaitUpX[i] = MathMax(BufWaitUpX[i], high[i]);
         if(time[i] - (datetime)BufWaitUpT[i] > TURN_WAIT_MIN * 60)
            BufWaitUpT[i] = 0;                            // не развернулось - забываем
         else if(BufWaitUpX[i] - close[i] >= turn)
         {
            BufWaitUpT[i] = 0;
            Show(time[i], +1, high[i], TurnTip(+1, BufWaitUpX[i]), live);
         }
      }
      if(BufWaitDnT[i] > 0)
      {
         BufWaitDnX[i] = MathMin(BufWaitDnX[i], low[i]);
         if(time[i] - (datetime)BufWaitDnT[i] > TURN_WAIT_MIN * 60)
            BufWaitDnT[i] = 0;
         else if(close[i] - BufWaitDnX[i] >= turn)
         {
            BufWaitDnT[i] = 0;
            Show(time[i], -1, low[i], TurnTip(-1, BufWaitDnX[i]), live);
         }
      }
   }

   ChartRedraw();
   return rates_total;
}

//+------------------------------------------------------------------+
// Стрелка на баре t: dir = +1 после роста (⇩), -1 после падения (⇧)
void Show(const datetime t, const int dir, const double price, const string tip, const bool live)
{
   DrawArrow(t, dir, price, tip);
   if(live) Notify(dir, tip, t);
}

//+------------------------------------------------------------------+
string MoveTip(const int dir, const double move, const int secs)
{
   return StringFormat("%s %.0f пт за %d мин", dir > 0 ? "Рост" : "Падение", move, (int)MathCeil(secs / 60.0));
}

//+------------------------------------------------------------------+
string TurnTip(const int dir, const double extreme)
{
   return StringFormat("Разворот после %s: %d пт от %s %s", dir > 0 ? "роста" : "падения", InpTurnPts,
                       dir > 0 ? "вершины" : "дна", DoubleToString(extreme, _Digits));
}

//+------------------------------------------------------------------+
string ObjName(const datetime t, const int dir)
{
   return PREFIX + IntegerToString((long)t) + (dir > 0 ? "u" : "d");
}

//+------------------------------------------------------------------+
// Стрелка против рывка: после роста ⇩ над баром, после падения ⇧ под баром
void DrawArrow(const datetime t, const int dir, const double price, const string tip)
{
   const string name = ObjName(t, dir);
   if(!ObjectCreate(0, name, OBJ_ARROW, 0, t, price)) return;
   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, dir > 0 ? ARROW_DN : ARROW_UP);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, ARROW_SIZE);
   ObjectSetInteger(0, name, OBJPROP_COLOR, dir > 0 ? CLR_DN : CLR_UP);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, dir > 0 ? ANCHOR_BOTTOM : ANCHOR_TOP);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   ObjectSetString (0, name, OBJPROP_TOOLTIP, tip);
}

//+------------------------------------------------------------------+
// Алерт - один раз на бар для каждой стороны
void Notify(const int dir, const string tip, const datetime bar)
{
   static datetime last[2];
   const int k = dir > 0 ? 0 : 1;
   if(last[k] == bar) return;
   last[k] = bar;

   const string tf = StringSubstr(EnumToString((ENUM_TIMEFRAMES)_Period), 7);
   if(InpAlert) Alert(StringFormat("%s %s: %s", _Symbol, tf, tip));
}
//+------------------------------------------------------------------+
