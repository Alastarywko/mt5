//+------------------------------------------------------------------+
//|                                                        Trend.mq5 |
//|   ТРЕНД: флэт, зарождение, продолжение и затухание тренда.       |
//|   Работает на ТФ графика, по закрытым барам, без перерисовки.    |
//|   Единица хода - ATR (средний истинный диапазон 20 баров).       |
//|                                                                  |
//|   Флэт: последние N баров (InpFlatBars, по умолчанию 20)         |
//|     уместились в 3 ATR(100). Прямоугольник от первого из них;    |
//|     растёт, пока закрытия внутри; если выше                      |
//|     4.5 ATR(100) - флэт размылся. Закрытие за границей - пробой. |
//|   Стрелок нет: куда вышли из флэта, видно по прямоугольнику.     |
//|   InpAlert - алерт, когда тренд из флэта прошёл 3 ATR (только    |
//|   из флэта, не рывком посреди движения; по умолчанию выключен).  |
//|   Тренд начинается пробоем флэта или рывком: закрытие на 3 ATR   |
//|     от экстремума 20 баров при прямолинейности хода >= 0.4       |
//|     (чистый ход / пройденный путь за 20 баров).                  |
//|   Зарождается - от начала (дно/вершина) пройдено < 3 ATR.        |
//|   Зародился   - пройдено 3 ATR.                                  |
//|   Продолжается - новый экстремум не старше 10 баров, откат       |
//|     < 1.5 ATR. Выдыхается - иначе. Конец - откат 3 ATR от        |
//|     экстремума или возврат за начало тренда.                     |
//|   Свечи красятся в цвета состояний только при InpPaint = true.   |
//|   Всё рисуется объектами, цвета - константы в коде (вкладки      |
//|   «Цвета» у индикатора нет).                                     |
//|                                                                  |
//|   Проверка на золоте 2022-2026: после любого состояния цена      |
//|   проходит +2 ATR по тренду раньше -2 ATR против в 49-51% на     |
//|   M1-M15 (монетка), на H1-H4 до 57% при 52-54% у любого бара     |
//|   (рост золота). После пробоя флэта дальше по пробою 48-51%.     |
//|   Самостоятельный индикатор.                                     |
//+------------------------------------------------------------------+
#property copyright   "2026"
#property version     "1.90"
#property description "ТРЕНД: флэт с границами, зарождение, продолжение и затухание тренда по ТФ графика. Без перерисовки."
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots   0

//===============================================================
// ПАРАМЕТРЫ
//===============================================================
input bool InpPaint    = false; // Красить свечи в цвет индикатора
input int  InpFlatBars = 20;    // Флэт: свечей подряд в узком коридоре (3 ATR100)
input bool InpAlert    = false; // Алерт: тренд из флэта прошёл 3 ATR

//===============================================================
// КОНСТАНТЫ (выбраны из соображений масштаба, не подгонялись)
//===============================================================
const int    ATR_N      = 20;     // ATR: окно, баров
const int    ATRL_N     = 100;    // Длинный ATR для ширины флэта
const int    W          = 20;     // Окно рывка и прямолинейности хода, баров
const double FLAT_K     = 3.0;    // Флэт: N баров в пределах 3 ATR(100)
const double FLAT_MAX   = 4.5;    // Флэт размылся: шире 4.5 ATR(100)
const double START_MOVE = 3.0;    // Тренд рывком: закрытие на 3 ATR от экстремума 20 баров
const double START_ER   = 0.4;    //   и прямолинейность хода не ниже 0.4 (у случайного блуждания ~0.2)
const double CONFIRM    = 3.0;    // Зародился: от начала пройдено 3 ATR
const int    FRESH      = 10;     // Продолжается: новый экстремум не старше 10 баров
const double PULL_WEAK  = 1.5;    //   и откат меньше 1.5 ATR
const double PULL_END   = 3.0;    // Конец: откат 3 ATR от экстремума
const int    MAX_BOXES  = 1000;   // Прямоугольников флэта на графике - последние N
const int    MAX_PAINT  = 1500;   // Раскрашенных свечей - последние N баров
const int    BODY_W     = 3;      // Толщина тела раскрашенной свечи, px
const string PREFIX     = "Trend_";
int          g_FW       = 20;     // окно флэта, свечей (InpFlatBars)
int          START_BAR  = ATRL_N + W;   // первый бар с полной историей; пересчитывается в OnInit
color        PAINT_CLR[7] = {clrDarkGray, clrMediumAquamarine, clrLimeGreen, clrOlive, clrLightSalmon, clrRed, clrSienna};
                                  // флэт, ↑ зарожд., ↑ продолж., ↑ выдых., ↓ зарожд., ↓ продолж., ↓ выдых.

//===============================================================
// СОСТОЯНИЕ
//===============================================================
double g_cumTR[], g_cumPath[];   // накопленные суммы, индекс t+1
int    g_st[];                   // 0 нет, 1 флэт, 2/3/4 вверх зарожд./продолж./выдыхается, 5/6/7 вниз
int    g_next = 0;               // следующий бар для обработки

// машина состояний
int    d = 0, since = 0, tstart = 0;
double origin = 0, ext = 0;
bool   cf = false, inflat = false;
bool   fromFlat = false;         // тренд начался пробоем флэта (только по таким алерт)
double flo = 0, fhi = 0;
int    fs = 0;

// флэты
int    nf = 0;
int    fStart[], fEnd[], fOut[];  // fEnd = -1 пока идёт
double fLo[], fHi[];

// сигналы «зародился»: бар, на закрытии которого тренд подтвердился (для алерта)
int    sigBar[], sigDir[], nsig = 0;

//+------------------------------------------------------------------+
double A20(int t)  { return (g_cumTR[t + 1] - g_cumTR[t + 1 - ATR_N]) / ATR_N; }
double A100(int t) { return (g_cumTR[t + 1] - g_cumTR[t + 1 - ATRL_N]) / ATRL_N; }
double ER(int t, const double &c[])
{
   double path = g_cumPath[t + 1] - g_cumPath[t + 1 - W];
   return (path > 0 ? MathAbs(c[t] - c[t - W]) / path : 0.0);
}

void PrefixAt(int t, const double &h[], const double &l[], const double &c[])
{
   double pc = (t > 0 ? c[t - 1] : c[0]);
   double tr = MathMax(h[t], pc) - MathMin(l[t], pc);
   g_cumTR[t + 1]   = g_cumTR[t] + tr;
   g_cumPath[t + 1] = g_cumPath[t] + (t > 0 ? MathAbs(c[t] - c[t - 1]) : 0.0);
}

void NewFlat(int t, double lo, double hi)
{
   if(nf >= ArraySize(fStart))
   {
      int sz = nf + 256;
      ArrayResize(fStart, sz); ArrayResize(fEnd, sz); ArrayResize(fOut, sz); ArrayResize(fLo, sz); ArrayResize(fHi, sz);
   }
   fStart[nf] = t - g_FW + 1; fEnd[nf] = -1; fOut[nf] = 0; fLo[nf] = lo; fHi[nf] = hi;
   nf++;
}

void AddSig(int t, int dir)
{
   if(nsig >= ArraySize(sigBar)) { ArrayResize(sigBar, nsig + 256); ArrayResize(sigDir, nsig + 256); }
   sigBar[nsig] = t; sigDir[nsig] = dir; nsig++;
}

void ResetMachine()
{
   d = 0; since = 0; tstart = 0; origin = 0; ext = 0; cf = false; fromFlat = false;
   inflat = false; flo = 0; fhi = 0; fs = 0; nf = 0; nsig = 0;
}

//+------------------------------------------------------------------+
//| Один закрытый бар                                                |
//+------------------------------------------------------------------+
void Step(int t, const double &h[], const double &l[], const double &c[])
{
   g_st[t] = 0;
   if(t < START_BAR) return;
   double A = A20(t), AL = A100(t);
   if(A <= 0) return;
   int confDir = 0;

   if(inflat)
   {
      if(c[t] > fhi || c[t] < flo)                                   // пробой флэта
      {
         int bd = (c[t] > fhi ? 1 : -1);
         fOut[nf - 1] = bd; fEnd[nf - 1] = t;
         inflat = false;
         d = bd; tstart = t; since = 0; cf = false; fromFlat = true;
         origin = (bd > 0 ? flo : fhi); ext = (bd > 0 ? h[t] : l[t]);
      }
      else
      {
         if(h[t] > fhi) fhi = h[t];
         if(l[t] < flo) flo = l[t];
         fLo[nf - 1] = flo; fHi[nf - 1] = fhi;
         if(fhi - flo > FLAT_MAX * AL) { inflat = false; fEnd[nf - 1] = t; }   // размылся
         else { g_st[t] = 1; return; }
      }
   }

   if(d != 0)
   {
      double pr, pb; bool broke;
      if(d > 0)
      {
         if(h[t] >= ext) { ext = h[t]; since = 0; } else since++;
         pr = (ext - origin) / A; pb = (ext - c[t]) / A; broke = (c[t] < origin);
      }
      else
      {
         if(l[t] <= ext) { ext = l[t]; since = 0; } else since++;
         pr = (origin - ext) / A; pb = (c[t] - ext) / A; broke = (c[t] > origin);
      }
      if(pb >= PULL_END || broke) d = 0;
      else
      {
         int s;
         if(pr < CONFIRM && !cf)                     s = 2;
         else if(since <= FRESH && pb < PULL_WEAK)   s = 3;
         else                                        s = 4;
         if(s >= 3 && !cf) { confDir = d; cf = true; }
         g_st[t] = (d > 0 ? s : s + 3);
      }
   }

   bool flatNow = false;
   if(d == 0 || g_st[t] == 4 || g_st[t] == 7)
   {
      double hh = h[t], ll = l[t];
      for(int k = t - g_FW + 1; k < t; k++) { if(h[k] > hh) hh = h[k]; if(l[k] < ll) ll = l[k]; }
      if(hh - ll <= FLAT_K * AL)
      {
         inflat = true; flo = ll; fhi = hh; fs = t - g_FW + 1; d = 0;
         g_st[t] = 1;
         NewFlat(t, ll, hh);
         flatNow = true;
      }
   }

   if(!flatNow && d == 0)
   {
      double lo20 = l[t], hi20 = h[t];
      for(int k = t - W + 1; k < t; k++) { if(l[k] < lo20) lo20 = l[k]; if(h[k] > hi20) hi20 = h[k]; }
      double er = ER(t, c);
      if(c[t] - lo20 >= START_MOVE * A && er >= START_ER)
      {
         d = 1; origin = lo20; ext = hi20; since = 0; tstart = t; cf = false; fromFlat = false;
         g_st[t] = 2;
      }
      else if(hi20 - c[t] >= START_MOVE * A && er >= START_ER)
      {
         d = -1; origin = hi20; ext = lo20; since = 0; tstart = t; cf = false; fromFlat = false;
         g_st[t] = 5;
      }
   }

   if(confDir != 0 && fromFlat) AddSig(t, confDir);      // посреди движения (без флэта) алерта нет
}

//+------------------------------------------------------------------+
//| Рисование объектами                                              |
//+------------------------------------------------------------------+
color BoxColor()
{
   color bg = (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND);
   int r = bg & 0xFF, g = (bg >> 8) & 0xFF, b = (bg >> 16) & 0xFF;
   return (0.299 * r + 0.587 * g + 0.114 * b < 128 ? C'55,55,62' : C'228,228,232');
}

void Hidden(string nm)
{
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN, true);
}

void DrawBox(int k, const datetime &time[], int lastClosed)
{
   string nm = PREFIX + "F" + IntegerToString(k);
   int e = (fEnd[k] >= 0 ? fEnd[k] : lastClosed);
   datetime t1 = time[fStart[k]], t2 = time[e];
   if(ObjectFind(0, nm) < 0)
   {
      ObjectCreate(0, nm, OBJ_RECTANGLE, 0, t1, fHi[k], t2, fLo[k]);
      ObjectSetInteger(0, nm, OBJPROP_FILL, true);
      ObjectSetInteger(0, nm, OBJPROP_BACK, true);
      ObjectSetInteger(0, nm, OBJPROP_COLOR, BoxColor());
      Hidden(nm);
   }
   ObjectMove(0, nm, 0, t1, fHi[k]);
   ObjectMove(0, nm, 1, t2, fLo[k]);
   string res = (fEnd[k] < 0 ? "идёт" : (fOut[k] > 0 ? "пробит вверх" : (fOut[k] < 0 ? "пробит вниз" : "размылся")));
   ObjectSetString(0, nm, OBJPROP_TOOLTIP, StringFormat("Флэт %s - %s, %d баров, %s",
                   DoubleToString(fLo[k], _Digits), DoubleToString(fHi[k], _Digits), e - fStart[k] + 1, res));
}

//--- раскраска свечи: тень и тело линиями
void PaintBar(int t, const datetime &time[], const double &open[], const double &high[], const double &low[], const double &close[])
{
   int s = g_st[t];
   if(s == 0) return;
   string id = IntegerToString((long)time[t]);
   string wk = PREFIX + "Pw" + id, bd = PREFIX + "Pb" + id;
   color clr = PAINT_CLR[s - 1];
   if(ObjectFind(0, wk) < 0) { ObjectCreate(0, wk, OBJ_TREND, 0, time[t], low[t], time[t], high[t]); Hidden(wk); }
   if(ObjectFind(0, bd) < 0) { ObjectCreate(0, bd, OBJ_TREND, 0, time[t], open[t], time[t], close[t]); Hidden(bd); }
   ObjectMove(0, wk, 0, time[t], low[t]);  ObjectMove(0, wk, 1, time[t], high[t]);
   ObjectMove(0, bd, 0, time[t], open[t]); ObjectMove(0, bd, 1, time[t], close[t]);
   ObjectSetInteger(0, wk, OBJPROP_COLOR, clr); ObjectSetInteger(0, wk, OBJPROP_WIDTH, 1);
   ObjectSetInteger(0, bd, OBJPROP_COLOR, clr); ObjectSetInteger(0, bd, OBJPROP_WIDTH, BODY_W);
   ObjectSetInteger(0, wk, OBJPROP_RAY_RIGHT, false); ObjectSetInteger(0, bd, OBJPROP_RAY_RIGHT, false);
}

string TfName() { return StringSubstr(EnumToString((ENUM_TIMEFRAMES)Period()), 7); }

//+------------------------------------------------------------------+
int OnInit()
{
   IndicatorSetString(INDICATOR_SHORTNAME, "ТРЕНД");
   g_FW = MathMax(3, MathMin(1000, InpFlatBars));
   if(g_FW != InpFlatBars) PrintFormat("ТРЕНД: свечей флэта %d вне 3-1000, беру %d", InpFlatBars, g_FW);
   START_BAR = ATRL_N + MathMax(W, g_FW);
   GlobalVariableDel("trend_hide_" + IntegerToString(ChartID()));   // состояние панели из версий 1.00-1.10
   g_next = 0;
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, PREFIX);
   ChartRedraw();
}

int OnCalculate(const int rates_total, const int prev_calculated, const datetime &time[],
                const double &open[], const double &high[], const double &low[], const double &close[],
                const long &tick_volume[], const long &volume[], const int &spread[])
{
   if(rates_total < START_BAR + 10) return 0;
   int last = rates_total - 2;                           // последний закрытый бар
   bool full = (prev_calculated == 0 || g_next == 0 || g_next > last + 1);

   ArrayResize(g_cumTR, rates_total + 1); ArrayResize(g_cumPath, rates_total + 1);
   ArrayResize(g_st, rates_total);

   if(full)
   {
      ObjectsDeleteAll(0, PREFIX);
      ResetMachine();
      g_cumTR[0] = 0; g_cumPath[0] = 0;
      ArrayInitialize(g_st, 0);
      g_next = 0;
   }
   if(g_next > last + 1) g_next = last + 1;
   int first = g_next;
   bool processed = (first <= last);
   int nsig0 = nsig;

   for(int t = first; t <= last; t++)
   {
      PrefixAt(t, high, low, close);
      Step(t, high, low, close);
   }
   g_next = last + 1;

   if(full)
   {
      int cnt[8]; ArrayInitialize(cnt, 0);
      for(int t = START_BAR; t <= last; t++) cnt[g_st[t]]++;
      int tot = last - START_BAR + 1;
      PrintFormat("ТРЕНД %s %s: баров %d с %s; доли состояний %%: %.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f; флэтов %d; трендов из флэта %d",
                  _Symbol, TfName(), rates_total, TimeToString(time[0]), 100.0 * cnt[0] / tot, 100.0 * cnt[1] / tot, 100.0 * cnt[2] / tot,
                  100.0 * cnt[3] / tot, 100.0 * cnt[4] / tot, 100.0 * cnt[5] / tot, 100.0 * cnt[6] / tot, 100.0 * cnt[7] / tot, nf, nsig);
      for(int k = MathMax(0, nf - MAX_BOXES); k < nf; k++) DrawBox(k, time, last);
      if(InpPaint) for(int t = MathMax(START_BAR, last - MAX_PAINT + 1); t <= last; t++) PaintBar(t, time, open, high, low, close);
      ChartRedraw();
   }
   else if(processed)
   {
      for(int k = MathMax(0, nf - 3); k < nf; k++) DrawBox(k, time, last);                       // идущий и только что закрытые
      if(InpAlert)
         for(int k = nsig0; k < nsig; k++)
            if(sigBar[k] == last)                         // только свежая, не догоняющая после обрыва связи
               Alert(StringFormat("ТРЕНД %s %s: тренд %s из флэта, вход по %s", _Symbol, TfName(),
                                  sigDir[k] > 0 ? "вверх" : "вниз", DoubleToString(open[last + 1], _Digits)));
      if(InpPaint) for(int t = first; t <= last; t++) PaintBar(t, time, open, high, low, close);
      ChartRedraw();
   }
   return rates_total;
}
//+------------------------------------------------------------------+
