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
//|   Стрелка ↑↓ - на пробойной свече (закрытие за границей флэта).  |
//|   Предварительно - за InpPreSec секунд до её закрытия, если цена |
//|   уже за границей (алерт PRE). Вернулась в коробку до закрытия - |
//|   стрелка исчезает. На закрытии стрелка остаётся навсегда.       |
//|   InpPreSec = 0 - стрелка только на закрытии свечи.              |
//|   Размывшийся флэт и тренд рывком посреди движения стрелки не    |
//|   получают. InpAlert - алерт при стрелке (выключен): PRE за      |
//|   InpPreSec секунд, иначе - на закрытии пробойной свечи. В       |
//|   тексте алерта направление сделки: BUY вверх, SELL вниз.        |
//|   Тренд начинается пробоем флэта или рывком: закрытие на 3 ATR   |
//|     от экстремума 20 баров при прямолинейности хода >= 0.4       |
//|     (чистый ход / пройденный путь за 20 баров).                  |
//|   Зарождается - от начала (дно/вершина) пройдено < 3 ATR.        |
//|   Зародился   - пройдено 3 ATR.                                  |
//|   Продолжается - новый экстремум не старше 10 баров, откат       |
//|     < 1.5 ATR. Выдыхается - иначе. Конец - откат 3 ATR от        |
//|     экстремума или возврат за начало тренда.                     |
//|   InpStats (или кнопка Trend stat справа вверху) - панель по      |
//|   стрелкам: сколько всего, сколько профитных при целях 400/700/  |
//|   1000 пт с таким же стопом, и сколько проходит после стрелки.   |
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
#property version     "2.20"
#property description "ТРЕНД: флэт с границами, зарождение, продолжение и затухание тренда по ТФ графика. Без перерисовки."
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots   0

//===============================================================
// ПАРАМЕТРЫ
//===============================================================
input bool InpPaint    = false; // Красить свечи в цвет индикатора
input int  InpFlatBars = 20;    // Флэт: свечей подряд в узком коридоре (3 ATR100)
input bool InpAlert    = false; // Алерт при выходе из флэта
input int  InpPreSec   = 5;     // Стрелка за N секунд до закрытия пробойной свечи (0 - на закрытии)
input bool InpStats    = false; // Панель статистики по стрелкам (кнопка Stat на графике)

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
const int    MAX_SIG    = 1000;   // Стрелок - последние N
const int    MAX_PAINT  = 1500;   // Раскрашенных свечей - последние N баров
const int    ARROW_UP   = 225;    // Wingdings: тонкая стрелка вверх - выход из флэта вверх
const int    ARROW_DN   = 226;    // тонкая стрелка вниз
const color  CLR_UP     = clrLimeGreen;
const color  CLR_DN     = clrRed;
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
bool   fromFlat = false;         // тренд начался пробоем флэта
double flo = 0, fhi = 0;
int    fs = 0;

// флэты
int    nf = 0;
int    fStart[], fEnd[], fOut[];  // fEnd = -1 пока идёт
double fLo[], fHi[];

// выходы из флэта: бар, на закрытии которого флэт пробит (стрелка - на нём)
int    sigBar[], sigDir[], nsig = 0;

// предварительный сигнал на формирующейся свече
datetime g_formTime = 0;         // время формирующейся свечи, для которой посчитано состояние
datetime g_preAlertBar = 0;      // свеча, по которой уже был алерт PRE
string   PRE_NAME = "Trend_Pre";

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

   if(inflat)
   {
      if(c[t] > fhi || c[t] < flo)                                   // пробой флэта
      {
         int bd = (c[t] > fhi ? 1 : -1);
         fOut[nf - 1] = bd; fEnd[nf - 1] = t;
         inflat = false;
         d = bd; tstart = t; since = 0; cf = false; fromFlat = true;
         origin = (bd > 0 ? flo : fhi); ext = (bd > 0 ? h[t] : l[t]);
         AddSig(t, bd);                                               // стрелка на выходе из флэта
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
         if(s >= 3) cf = true;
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

void Arrow(string nm, datetime t, double price, bool up, string tip)
{
   if(ObjectFind(0, nm) < 0)
   {
      ObjectCreate(0, nm, OBJ_ARROW, 0, t, price);
      Hidden(nm);
   }
   ObjectMove(0, nm, 0, t, price);
   ObjectSetInteger(0, nm, OBJPROP_ARROWCODE, up ? ARROW_UP : ARROW_DN);
   ObjectSetInteger(0, nm, OBJPROP_ANCHOR, up ? ANCHOR_TOP : ANCHOR_BOTTOM);
   ObjectSetInteger(0, nm, OBJPROP_COLOR, up ? CLR_UP : CLR_DN);
   ObjectSetInteger(0, nm, OBJPROP_WIDTH, 2);
   ObjectSetString(0, nm, OBJPROP_TOOLTIP, tip);
}

//--- стрелка на пробойной свече (закрылась за границей флэта)
void DrawSig(int k, const datetime &time[], const double &open[], const double &high[], const double &low[], int rates_total)
{
   int t = sigBar[k], t1 = t + 1;
   if(t1 > rates_total - 1) return;
   bool up = (sigDir[k] > 0);
   Arrow(PREFIX + "A" + IntegerToString(k), time[t], up ? low[t] : high[t], up,
         StringFormat("Выход из флэта %s: свеча %s закрылась за границей. Открытие следующей свечи %s - %s",
                      up ? "вверх" : "вниз", TimeToString(time[t]), TimeToString(time[t1]), DoubleToString(open[t1], _Digits)));
}

//--- за InpPreSec секунд до закрытия: цена уже за границей идущего флэта
void OnTimer()
{
   if(InpPreSec <= 0) return;
   datetime bar = iTime(_Symbol, _Period, 0);
   int barSec = PeriodSeconds(_Period);
   if(bar == 0 || barSec <= 0) return;
   if(bar != g_formTime) return;                                    // состояние ещё не досчитано до этой свечи
   int remain = (int)(bar + barSec - TimeCurrent());
   if(remain < 0) return;                                           // свеча кончилась, ждём первого тика следующей
   if(remain > InpPreSec) { if(ObjectFind(0, PRE_NAME) >= 0) { ObjectDelete(0, PRE_NAME); ChartRedraw(); } return; }

   double c = iClose(_Symbol, _Period, 0);
   int dir = (inflat ? (c > fhi ? 1 : (c < flo ? -1 : 0)) : 0);
   if(dir == 0)
   {
      if(ObjectFind(0, PRE_NAME) >= 0) { ObjectDelete(0, PRE_NAME); ChartRedraw(); }
      return;
   }
   bool up = (dir > 0);
   double lvl = (up ? fhi : flo);
   Arrow(PRE_NAME, bar, up ? iLow(_Symbol, _Period, 0) : iHigh(_Symbol, _Period, 0), up,
         StringFormat("Предварительно: до закрытия %d сек цена %s %s границы флэта %s. Вернётся в коробку до закрытия - стрелка исчезнет",
                      remain, DoubleToString(c, _Digits), up ? "выше" : "ниже", DoubleToString(lvl, _Digits)));
   ChartRedraw();
   if(InpAlert && g_preAlertBar != bar)
   {
      Alert(StringFormat("ТРЕНД %s %s: PRE %s - выход из флэта %s, до закрытия %d сек, цена %s", _Symbol, TfName(),
                         up ? "BUY" : "SELL", up ? "вверх" : "вниз", remain, DoubleToString(c, _Digits)));
      g_preAlertBar = bar;
   }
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

//===============================================================
// ПАНЕЛЬ СТАТИСТИКИ ПО СТРЕЛКАМ (кнопка Stat справа вверху, как в metka)
//===============================================================
int          STAT_T[3] = {400, 700, 1000};   // цель и такой же стоп, пунктов
const int    STAT_HZ   = 60;                 // горизонт замера хода, баров
const int    STAT_CAP  = 2000;               // предел поиска касания, баров
const string STAT_PFX  = PREFIX + "Z";       // объекты панели
const string STAT_BTN  = PREFIX + "Btn";

bool     g_statOn   = false;
int      g_statNsig = -1;                    // при каком числе стрелок посчитано
int      g_sTot = 0, g_sB = 0, g_sS = 0;
int      g_sHit[3][2], g_sDec[3][2], g_sAmb[3], g_sNone[3];
double   g_sMFE = 0, g_sMAE = 0, g_sNet = 0, g_sATR = 0, g_sSpr = 0;
datetime g_sFrom = 0, g_sTo = 0;

string StatKey() { return "trend_stat_" + IntegerToString(ChartID()); }

color TxtColor()
{
   color bg = (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND);
   int r = bg & 0xFF, g = (bg >> 8) & 0xFF, b = (bg >> 16) & 0xFF;
   return (0.299 * r + 0.587 * g + 0.114 * b < 128 ? clrWhite : clrBlack);
}

//--- один проход по всем стрелкам графика
void StatCalc(const int rates_total, const datetime &time[], const double &open[],
              const double &high[], const double &low[], const double &close[], const int &spread[])
{
   g_sTot = 0; g_sB = 0; g_sS = 0;
   g_sMFE = 0; g_sMAE = 0; g_sNet = 0; g_sATR = 0; g_sSpr = 0;
   g_sFrom = 0; g_sTo = 0;
   for(int i = 0; i < 3; i++)
   {
      g_sAmb[i] = 0; g_sNone[i] = 0;
      g_sHit[i][0] = 0; g_sHit[i][1] = 0; g_sDec[i][0] = 0; g_sDec[i][1] = 0;
   }
   int last = rates_total - 2;
   for(int k = 0; k < nsig; k++)
   {
      int t = sigBar[k], dir = sigDir[k];
      if(t + 1 > last) continue;                            // бара входа ещё нет
      int di = (dir > 0 ? 0 : 1);
      double e = open[t + 1];                               // вход - открытие свечи после стрелки
      g_sTot++;
      if(dir > 0) g_sB++; else g_sS++;
      if(g_sFrom == 0) g_sFrom = time[t];
      g_sTo = time[t];
      g_sSpr += spread[t];
      g_sATR += A20(t) / _Point;
      //--- ход за STAT_HZ баров
      int e1 = MathMin(t + STAT_HZ, last);
      double hi = high[t + 1], lo = low[t + 1];
      for(int j = t + 1; j <= e1; j++)
      {
         if(high[j] > hi) hi = high[j];
         if(low[j]  < lo) lo = low[j];
      }
      g_sMFE += (dir > 0 ? hi - e : e - lo) / _Point;
      g_sMAE += (dir > 0 ? e - lo : hi - e) / _Point;
      g_sNet += (dir > 0 ? close[e1] - e : e - close[e1]) / _Point;
      //--- что пришло первым: цель или такой же стоп
      for(int i = 0; i < 3; i++)
      {
         double T = STAT_T[i] * _Point;
         double tgt = e + dir * T, stp = e - dir * T;
         int jend = MathMin(t + STAT_CAP, last), res = 0;
         for(int j = t + 1; j <= jend; j++)
         {
            bool ht = (dir > 0 ? high[j] >= tgt : low[j]  <= tgt);
            bool hs = (dir > 0 ? low[j]  <= stp : high[j] >= stp);
            if(ht && hs) { res = 2; break; }                // в одном баре - порядок неизвестен
            if(ht)       { res = 1; break; }
            if(hs)       { res = -1; break; }
         }
         if(res == 0) { g_sNone[i]++; continue; }
         g_sDec[i][di]++;
         if(res == 1) g_sHit[i][di]++;
         else if(res == 2) g_sAmb[i]++;                     // спорный считаем стопом
      }
   }
   if(g_sTot > 0)
   {
      g_sMFE /= g_sTot; g_sMAE /= g_sTot; g_sNet /= g_sTot;
      g_sATR /= g_sTot; g_sSpr /= g_sTot;
   }
   //--- те же числа в журнал, чтобы панель можно было сверить
   double p3[3], h3[3], b3[3];
   for(int i = 0; i < 3; i++)
   {
      int dec = g_sDec[i][0] + g_sDec[i][1], hit = g_sHit[i][0] + g_sHit[i][1];
      p3[i] = (dec > 0 ? 100.0 * hit / dec : 0);
      h3[i] = (dec > 0 ? 100.0 * (hit + g_sAmb[i]) / dec : 0);
      b3[i] = 100.0 * (STAT_T[i] + g_sSpr) / (2.0 * STAT_T[i]);
   }
   PrintFormat("ТРЕНД %s %s панель: стрелок %d (BUY %d / SELL %d); за %d баров в сторону %.0f, против %.0f, чистый %+.0f пт; ATR %.0f, спред %.0f пт; цель 400/700/1000 пт: %.1f-%.1f%% / %.1f-%.1f%% / %.1f-%.1f%% при безубытке %.1f%%/%.1f%%/%.1f%%",
               _Symbol, TfName(), g_sTot, g_sB, g_sS, STAT_HZ, g_sMFE, g_sMAE, g_sNet, g_sATR, g_sSpr,
               p3[0], h3[0], p3[1], h3[1], p3[2], h3[2], b3[0], b3[1], b3[2]);
}

void StatLabel(string id, string text, color clr, int y)
{
   string nm = STAT_PFX + id;
   if(ObjectFind(0, nm) < 0) ObjectCreate(0, nm, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, nm, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, nm, OBJPROP_XDISTANCE, 14);
   ObjectSetInteger(0, nm, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, nm, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
   ObjectSetString(0, nm, OBJPROP_TEXT, text);
   ObjectSetString(0, nm, OBJPROP_FONT, "Consolas");
   ObjectSetInteger(0, nm, OBJPROP_FONTSIZE, 9);
   ObjectSetInteger(0, nm, OBJPROP_COLOR, clr);
   Hidden(nm);
}

void StatBg(int rows)
{
   string nm = STAT_PFX + "BG";
   if(ObjectFind(0, nm) < 0) ObjectCreate(0, nm, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, nm, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, nm, OBJPROP_XDISTANCE, 8);
   ObjectSetInteger(0, nm, OBJPROP_YDISTANCE, 12);
   ObjectSetInteger(0, nm, OBJPROP_XSIZE, 900);
   ObjectSetInteger(0, nm, OBJPROP_YSIZE, 18 * rows + 12);
   ObjectSetInteger(0, nm, OBJPROP_BGCOLOR, (color)ChartGetInteger(0, CHART_COLOR_BACKGROUND));
   ObjectSetInteger(0, nm, OBJPROP_BORDER_TYPE, BORDER_FLAT);
   ObjectSetInteger(0, nm, OBJPROP_COLOR, BoxColor());
   ObjectSetInteger(0, nm, OBJPROP_BACK, false);
   Hidden(nm);
}

void StatButton()
{
   if(ObjectFind(0, STAT_BTN) < 0) ObjectCreate(0, STAT_BTN, OBJ_BUTTON, 0, 0, 0);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_XDISTANCE, 150);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_YDISTANCE, 45);     // ниже кнопки metka
   ObjectSetInteger(0, STAT_BTN, OBJPROP_XSIZE, 90);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_YSIZE, 22);
   ObjectSetString(0, STAT_BTN, OBJPROP_TEXT, g_statOn ? "Stat off" : "Trend stat");
   ObjectSetString(0, STAT_BTN, OBJPROP_FONT, "Arial Bold");
   ObjectSetInteger(0, STAT_BTN, OBJPROP_FONTSIZE, 9);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_COLOR, clrWhite);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_BGCOLOR, g_statOn ? clrOrangeRed : clrSeaGreen);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_BORDER_COLOR, g_statOn ? clrOrangeRed : clrSeaGreen);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_STATE, false);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_SELECTABLE, false);
}

void StatDraw()
{
   int none = g_sNone[0] + g_sNone[1] + g_sNone[2];
   StatBg(none > 0 ? 7 : 6);
   color tc = TxtColor();
   int y = 18;
   if(g_sTot == 0)
   {
      StatLabel("H", "ТРЕНД: стрелок на графике нет", tc, y);
      return;
   }
   StatLabel("H", StringFormat("ТРЕНД %s %s | стрелок %d (BUY %d / SELL %d) | %s - %s | вход по открытию свечи после стрелки",
             _Symbol, TfName(), g_sTot, g_sB, g_sS,
             TimeToString(g_sFrom, TIME_DATE), TimeToString(g_sTo, TIME_DATE)), tc, y);
   y += 18;
   StatLabel("M", StringFormat("проходит за %d баров: в сторону стрелки %.0f пт | против %.0f пт | чистый ход %+.0f пт | ATR %.0f пт | спред %.0f пт",
             STAT_HZ, g_sMFE, g_sMAE, g_sNet, g_sATR, g_sSpr), tc, y);
   y += 18;
   StatLabel("T", "профитные - цель пришла раньше такого же стопа; диапазон от спорных свечей, где задело и цель, и стоп:", tc, y);
   y += 18;
   for(int i = 0; i < 3; i++)
   {
      int dec = g_sDec[i][0] + g_sDec[i][1], hit = g_sHit[i][0] + g_sHit[i][1];
      double lo  = (dec > 0 ? 100.0 * hit / dec : 0);                       // спорные - стопом
      double hi  = (dec > 0 ? 100.0 * (hit + g_sAmb[i]) / dec : 0);         // спорные - целью
      double loB = (g_sDec[i][0] > 0 ? 100.0 * g_sHit[i][0] / g_sDec[i][0] : 0);
      double loS = (g_sDec[i][1] > 0 ? 100.0 * g_sHit[i][1] / g_sDec[i][1] : 0);
      double be  = 100.0 * (STAT_T[i] + g_sSpr) / (2.0 * STAT_T[i]);
      StatLabel("R" + IntegerToString(i),
         StringFormat("  цель %4d пт: ВСЕ %.1f-%.1f%% (%d-%d из %d) | BUY от %.1f%% | SELL от %.1f%% | спорных %.1f%% | безубыток %.1f%%",
                      STAT_T[i], lo, hi, hit, hit + g_sAmb[i], dec, loB, loS,
                      (dec > 0 ? 100.0 * g_sAmb[i] / dec : 0), be),
         (0.5 * (lo + hi) >= be ? clrLimeGreen : clrRed), y);
      y += 18;
   }
   if(none > 0)
      StatLabel("N", StringFormat("не дошло ни до цели, ни до стопа за %d баров: %d / %d / %d стрелок",
                STAT_CAP, g_sNone[0], g_sNone[1], g_sNone[2]), tc, y);
}

//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(id != CHARTEVENT_OBJECT_CLICK || sparam != STAT_BTN) return;
   g_statOn = !g_statOn;
   GlobalVariableSet(StatKey(), g_statOn ? 1.0 : 0.0);
   ObjectSetInteger(0, STAT_BTN, OBJPROP_STATE, false);
   if(!g_statOn)
   {
      ObjectsDeleteAll(0, STAT_PFX);
      StatButton();
      ChartRedraw();
      return;
   }
   g_statNsig = -1;
   ChartSetSymbolPeriod(0, _Symbol, _Period);   // пересчёт: панель рисуется в OnCalculate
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
   g_statOn = (GlobalVariableCheck(StatKey()) ? GlobalVariableGet(StatKey()) > 0.5 : InpStats);
   g_statNsig = -1;
   g_next = 0; g_formTime = 0; g_preAlertBar = 0;
   if(InpPreSec > 0) EventSetTimer(1);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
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
   g_formTime = time[last + 1];
   if(processed) ObjectDelete(0, PRE_NAME);              // свеча закрылась: дальше решает закрытие

   if(full)
   {
      int cnt[8]; ArrayInitialize(cnt, 0);
      for(int t = START_BAR; t <= last; t++) cnt[g_st[t]]++;
      int tot = last - START_BAR + 1;
      PrintFormat("ТРЕНД %s %s: баров %d с %s; доли состояний %%: %.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f; флэтов %d; стрелок %d",
                  _Symbol, TfName(), rates_total, TimeToString(time[0]), 100.0 * cnt[0] / tot, 100.0 * cnt[1] / tot, 100.0 * cnt[2] / tot,
                  100.0 * cnt[3] / tot, 100.0 * cnt[4] / tot, 100.0 * cnt[5] / tot, 100.0 * cnt[6] / tot, 100.0 * cnt[7] / tot, nf, nsig);
      for(int k = MathMax(0, nf - MAX_BOXES); k < nf; k++) DrawBox(k, time, last);
      for(int k = MathMax(0, nsig - MAX_SIG); k < nsig; k++) DrawSig(k, time, open, high, low, rates_total);
      if(InpPaint) for(int t = MathMax(START_BAR, last - MAX_PAINT + 1); t <= last; t++) PaintBar(t, time, open, high, low, close);
      ChartRedraw();
   }
   else if(processed)
   {
      for(int k = MathMax(0, nf - 3); k < nf; k++) DrawBox(k, time, last);                       // идущий и только что закрытые
      for(int k = nsig0; k < nsig; k++) DrawSig(k, time, open, high, low, rates_total);
      if(InpAlert)
         for(int k = nsig0; k < nsig; k++)
            if(sigBar[k] == last && time[last] != g_preAlertBar)   // свежая и без алерта PRE
               Alert(StringFormat("ТРЕНД %s %s: %s - выход из флэта %s на закрытии, открытие %s", _Symbol, TfName(),
                                  sigDir[k] > 0 ? "BUY" : "SELL", sigDir[k] > 0 ? "вверх" : "вниз",
                                  DoubleToString(open[last + 1], _Digits)));
      if(InpPaint) for(int t = first; t <= last; t++) PaintBar(t, time, open, high, low, close);
      ChartRedraw();
   }

   if(g_statOn)
   {
      if(full || g_statNsig != nsig)
      {
         StatCalc(rates_total, time, open, high, low, close, spread);
         g_statNsig = nsig;
         StatDraw();
         ChartRedraw();
      }
   }
   StatButton();
   return rates_total;
}
//+------------------------------------------------------------------+
