//+------------------------------------------------------------------+
//|                                                        otlet.mq5 |
//|           Non-repainting indicator v27                            |
//|           Развороты + сжатия + дивергенция + 4 фильтра            |
//+------------------------------------------------------------------+
#property copyright   "2026"
#property version     "28.00"
#property description "Неперерисовывающийся индикатор с комплексной фильтрацией"
#property indicator_chart_window
#property indicator_buffers 8
#property indicator_plots   3

// метки малюються об'єктами-трикутниками (як у Spike.mq5), буфери — лише дані
#property indicator_label1  "Buy"
#property indicator_type1   DRAW_NONE

#property indicator_label2  "Sell"
#property indicator_type2   DRAW_NONE

#property indicator_label3  "VWAP"
#property indicator_type3   DRAW_LINE
#property indicator_color3  clrDimGray
#property indicator_width3  1

//═══════════════════════════════════════════════════════════════
// ОСНОВНІ ПАРАМЕТРИ
//═══════════════════════════════════════════════════════════════
input int              InpCooldown    = 10;             // Мін. барів між сигналами


//═══════════════════════════════════════════════════════════════
// VWAP — ГОЛОВНЕ ДЖЕРЕЛО МЕТОК (відхил у пунктах).
// VWAP рахується ВСЕРЕДИНІ індикатора, як у Full VWAP: денний якір о 01:00
// за часом сервера, Σ((H+L+C)/3 × тиковий об'єм) / Σ(тиковий об'єм).
// Зовнішній індикатор VWAP на графіку не потрібен. Лінію можна сховати.
//═══════════════════════════════════════════════════════════════
enum ENUM_VWAP_MODE
{
   VWAP_TREND  = 0,   // ЗА ТРЕНДОМ: над лінією — лише BUY, під нею — лише SELL
   VWAP_CONTRA = 1,   // ПРОТИ: над лінією — SELL, під нею — BUY
   VWAP_DIST   = 2    // ТІЛЬКИ ВІДСТАНЬ: будь-який напрям, аби далеко від лінії
};
bool             InpVWAPEnabled   = true;         // VWAP: вкл/викл — ДЖЕРЕЛО
input bool             InpVWAPShow      = false;        // VWAP: показувати лінію
input ENUM_VWAP_MODE   InpVWAPMode      = VWAP_CONTRA;  // VWAP: режим
input int              InpVWAPDist      = 1000;          // VWAP: мін. відхилення ціни (пунктів)
const int        VWAP_ANCHOR_HOUR = 1;            // година денного якоря VWAP (сервер), як у Full VWAP

//═══════════════════════════════════════════════════════════════
// RSI MIXED ARROWS — ФІЛЬТР поверх джерела VWAP (&&).
// Сам меток НЕ створює — лише звужує те, що дав VWAP.
//═══════════════════════════════════════════════════════════════
input bool             InpRSIEnabled    = true;         // RSI-фільтр: вкл/викл
input int              InpRSIPeriod     = 14;           // RSI: період (завжди по Close)
input double           InpRSIMixA       = 70.0;         // Поріг A — SELL якщо RSI вище
input double           InpRSIMixB       = 30.0;         // Поріг Б — BUY якщо RSI нижче
input bool             InpRSICrossOnly  = false;        // Тільки на вході в зону (інакше — кожен бар у зоні)
input bool             InpRSIExitSignal = false;        // Додавати метку на ВИХОДІ з зони
int              InpArrowOffset   = 200;          // Зсув стрілки від бара (пунктів)

//═══════════════════════════════════════════════════════════════
// АЛЕРТИ
//═══════════════════════════════════════════════════════════════
int              InpPreSignalSec = 10;            // Попередження за N секунд
input bool             InpAlerts      = false;          // Алерти
bool             InpPush        = false;          // Push-повідомлення

//═══════════════════════════════════════════════════════════════
// СТАТИСТИКА
// Рахується завжди — від неї кольори трикутників. Лічильники на графіку сховані.
//═══════════════════════════════════════════════════════════════
bool                   InpStatShow    = true;          // Лічильники на графіку (зліва вгорі)
int                    InpStatHours   = 400;            // Період аналізу (годин)
input int              InpStatTarget  = 200;            // Ціль (пунктів)
input int              InpStatPullback = 1500;           // Відкат (пунктів, 0 = вимк)
int                    InpLookAhead   = 10;             // Меток вперед для сірих (1=наступна)
double                 InpDeposit     = 5000.0;         // Початковий депозит ($)
double                 InpLot         = 1.0;            // Лот (1 лот = $1 за 100 пунктів)

double BuyBuf[], SellBuf[];
double BuyClrBuf[], SellClrBuf[];
double VwapBuf[];                  // лінія VWAP (власний розрахунок)
double VwapPV[], VwapV[];          // накопичені Σ(ціна×об'єм) і Σ(об'єм) від якоря
double TimeBuf[];                  // час бара — для імен трикутників

int hRSI;
datetime lastAlertTime;
datetime lastDotBarTime;
bool     dotAlerted;
int      g_lastHour = -1;
int      g_prelossBar = -1;
int      g_prelossOrigClr = 0;

// метки — трикутники ▲▼ шрифтом Arial, як у Spike.mq5 (у Wingdings трикутника немає)
// кольори за індексом: 0 — ціль взята, 1 — ні, 2 — взята після відкату, 3 — взята пізніше
const int    TRI_SIZE    = 14;
const color  BUY_CLR[4]  = {clrLimeGreen,  clrBlack, clrSienna, clrGray};
const color  SELL_CLR[4] = {clrDarkViolet, clrBlack, clrSienna, clrGray};
// Індикатор можна ставити на графік кілька разів: у кожного екземпляра свій номер
// і свої імена об'єктів та GlobalVariable. Перший — "Mtk2…" (як і було),
// наступні — "Mtk2-2…", "Mtk2-3…". Лічильники кожного наступного — правіше.
const int    PANEL_STEP  = 300;         // зсув лічильників наступного екземпляра вправо, px
int    g_slot    = 1;                   // номер екземпляра на цьому графіку
string g_slotVar = "";                  // тимчасова GlobalVariable, що тримає цей номер
string g_tag, g_desc;                   // префікс імен і короткий опис налаштувань
string g_hideVar = "";                  // тимчасова GlobalVariable: лічильники згорнуті кліком
bool   g_statHidden = false;            // згорнуті — видно лише заголовок
string g_triPfx, g_statPfx, g_curPfx, g_dotUp, g_dotDn, g_sigTime, g_sigDir;
const string g_metkaCounterObj = "MtkCur_Count1";  // лічильник основної metka на цьому графіку
bool g_metkaCounters = false;                      // чи були лічильники metka на попередньому такті
string g_pageBtnMain, g_pageBtnMove, g_pageBtnDD, g_pageBtnOpt, g_pageBtnLoss, g_toggleBtnName;
int g_statsPage = 1;
bool g_pageChanged = false;

//+------------------------------------------------------------------+
int OnInit()
{
   // номер і імена — найпершими: OnDeinit чистить об'єкти за префіксом,
   // а з порожнім префіксом знищив би все на графіку
   for(g_slot = 1; g_slot < 100; g_slot++)
   {
      string v = "Mtk2Slot_" + IntegerToString(ChartID()) + "_" + IntegerToString(g_slot);
      if(!GlobalVariableCheck(v) && GlobalVariableTemp(v)) { g_slotVar = v; break; }
   }
   g_tag     = (g_slot == 1) ? "Mtk2" : "Mtk2-" + IntegerToString(g_slot);
   // згорнутість переживає зміну ТФ і налаштувань, зникає з видаленням індикатора
   g_hideVar    = "Mtk2Hide_" + IntegerToString(ChartID()) + "_" + IntegerToString(g_slot);
   g_statHidden = GlobalVariableCheck(g_hideVar);
   g_triPfx  = g_tag + "Tri_";
   g_statPfx = g_tag + "St_";
   g_curPfx  = g_tag + "Cur_";
   g_dotUp   = g_tag + "DotUp";
   g_dotDn   = g_tag + "DotDn";
   g_sigTime = g_tag + "Signal_Time";
   g_sigDir  = g_tag + "Signal_Dir";
   g_pageBtnMain   = g_tag + "PageMain";
   g_pageBtnMove   = g_tag + "PageMove";
   g_pageBtnDD     = g_tag + "PageDD";
   g_pageBtnOpt    = g_tag + "PageOpt";
   g_pageBtnLoss   = g_tag + "PageLoss";
   g_toggleBtnName = g_tag + "ToggleBtn";

   string mode = (InpVWAPMode == VWAP_TREND) ? "trend" : (InpVWAPMode == VWAP_CONTRA) ? "contra" : "dist";
   g_desc = StringFormat("%d pt, %s, RSI %s", InpVWAPDist, mode,
                         InpRSIEnabled ? StringFormat("%g/%g", InpRSIMixB, InpRSIMixA) : "off");

   SetIndexBuffer(0, BuyBuf,           INDICATOR_DATA);
   SetIndexBuffer(1, SellBuf,          INDICATOR_DATA);
   SetIndexBuffer(2, VwapBuf,          INDICATOR_DATA);
   SetIndexBuffer(3, BuyClrBuf,        INDICATOR_CALCULATIONS);
   SetIndexBuffer(4, SellClrBuf,       INDICATOR_CALCULATIONS);
   SetIndexBuffer(5, VwapPV,           INDICATOR_CALCULATIONS);
   SetIndexBuffer(6, VwapV,            INDICATOR_CALCULATIONS);
   SetIndexBuffer(7, TimeBuf,          INDICATOR_CALCULATIONS);
   PlotIndexSetDouble(2, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetInteger(2, PLOT_LINE_COLOR, clrDimGray);   // колір задається кодом
   PlotIndexSetInteger(2, PLOT_LINE_WIDTH, 1);            // найтонша
   if(!InpVWAPShow)
      PlotIndexSetInteger(2, PLOT_DRAW_TYPE, DRAW_NONE);   // рахуємо, але не малюємо

   for(int p = 0; p < 2; p++)
      PlotIndexSetDouble(p, PLOT_EMPTY_VALUE, EMPTY_VALUE);


   hRSI        = iRSI(_Symbol, _Period,   MathMax(2, InpRSIPeriod), PRICE_CLOSE);

   if(hRSI == INVALID_HANDLE)
   {
      Print("Mtk2: помилка створення хендлів");
      return(INIT_FAILED);
   }

   IndicatorSetString(INDICATOR_SHORTNAME, "otlet " + g_desc);

   lastAlertTime  = 0;
   lastDotBarTime = 0;
   dotAlerted     = false;
   g_pageChanged  = true;

   // CRITICAL: reset signal GlobalVars on init so EA never trades on stale
   // signal that was left over from a previous run with different filters
   GlobalVariableSet(g_sigTime, 0);
   GlobalVariableSet(g_sigDir,  0);

   EventSetTimer(1);
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   ObjectDelete(0, g_dotUp);
   ObjectDelete(0, g_dotDn);
   ObjectsDeleteAll(0, g_triPfx);
   ObjectsDeleteAll(0, g_statPfx);
   ObjectsDeleteAll(0, g_curPfx);
   ObjectDelete(0, g_pageBtnMain);
   ObjectDelete(0, g_pageBtnMove);
   ObjectDelete(0, g_pageBtnDD);
   ObjectDelete(0, g_pageBtnOpt);
   ObjectDelete(0, g_pageBtnLoss);
   ObjectDelete(0, g_toggleBtnName);
   if(g_slotVar != "") GlobalVariableDel(g_slotVar);   // номер вільний для наступного
   if(reason == REASON_REMOVE || reason == REASON_CHARTCLOSE)
      GlobalVariableDel(g_hideVar);                     // новий екземпляр — розгорнутий
   IndicatorRelease(hRSI);
}

//+------------------------------------------------------------------+
void OnChartEvent(const int id, const long &lparam,
                  const double &dparam, const string &sparam)
{
   // клік по заголовку лічильників — згорнути / розгорнути решту рядків
   if(id == CHARTEVENT_OBJECT_CLICK && sparam == g_curPfx + "Head")
   {
      g_statHidden = !g_statHidden;
      if(g_statHidden) GlobalVariableTemp(g_hideVar);
      else             GlobalVariableDel(g_hideVar);
      RefreshStats();
   }
}

//+------------------------------------------------------------------+
// Перерахунок статистики й лічильників поза OnCalculate (таймер, клік)
void RefreshStats()
{
   g_pageChanged = false;
   int bars = iBars(_Symbol, _Period);
   int minStart = MathMax(50, InpRSIPeriod * 3);
   if(bars > minStart + 2)
   {
      double tmpO[], tmpH[], tmpL[];
      datetime tmpT[];
      if(CopyOpen(_Symbol, _Period, 0, bars, tmpO) == bars &&
         CopyHigh(_Symbol, _Period, 0, bars, tmpH) == bars &&
         CopyLow(_Symbol, _Period, 0, bars, tmpL)  == bars &&
         CopyTime(_Symbol, _Period, 0, bars, tmpT)  == bars)
      {
         UpdateStatsPanel(bars, bars - 2, minStart, tmpO, tmpH, tmpL, tmpT);
      }
   }
}

//+------------------------------------------------------------------+
// Номер денної сесії VWAP: доба починається о VWAP_ANCHOR_HOUR за часом сервера
//+------------------------------------------------------------------+
long VwapSession(const datetime t)
{
   return ((long)t - VWAP_ANCHOR_HOUR * 3600) / 86400;
}

//+------------------------------------------------------------------+
void OnTimer()
{
   // лічильники metka з'явились або зникли — перемалювати свої
   bool metkaCnt = ObjectFind(0, g_metkaCounterObj) >= 0;
   if(metkaCnt != g_metkaCounters)
   {
      g_metkaCounters = metkaCnt;
      g_pageChanged   = true;
   }

   // auto-recalc on hour change
   MqlDateTime nowDt;
   TimeToStruct(TimeCurrent(), nowDt);
   if(g_lastHour >= 0 && nowDt.hour != g_lastHour)
      g_pageChanged = true;
   g_lastHour = nowDt.hour;

   if(g_pageChanged)
      RefreshStats();

   if(InpPreSignalSec <= 0)
      return;

   datetime barStart = iTime(_Symbol, _Period, 0);
   int      barSec   = PeriodSeconds(_Period);
   if(barSec <= 0) return;

   datetime barEnd   = barStart + barSec;
   datetime now      = TimeCurrent();
   int      remain   = (int)(barEnd - now);

   ObjectDelete(0, g_dotUp);
   ObjectDelete(0, g_dotDn);

   if(remain > InpPreSignalSec || remain < 0)
   {
      if(dotAlerted && g_prelossBar >= 0)
      {
         SetArrowColor(g_prelossBar, g_prelossOrigClr);
         g_prelossBar = -1;
         ChartRedraw(0);
      }
      dotAlerted = false;
      return;
   }

   int bars = iBars(_Symbol, _Period);
   int minBars = MathMax(50, InpRSIPeriod * 3) + 20;
   if(bars < minBars)
      return;

   //--- ціни
   double o[], h[], l[], c[];
   datetime t[];
   if(CopyOpen(_Symbol, _Period,  0, bars, o) <= 0) return;
   if(CopyHigh(_Symbol, _Period,  0, bars, h) <= 0) return;
   if(CopyLow(_Symbol, _Period,   0, bars, l) <= 0) return;
   if(CopyClose(_Symbol, _Period, 0, bars, c) <= 0) return;
   if(CopyTime(_Symbol, _Period,  0, bars, t) <= 0) return;

   double rsi[];
   int nRsiT = CopyBuffer(hRSI, 0, 0, bars, rsi);
   if(nRsiT <= 0) return;
   int offRsiT = bars - nRsiT;


   int i = bars - 1;
   bool preBuy = false, preSell = false;

   //--- ПОПЕРЕДЖЕННЯ рахується ТИМ САМИМ правилом, що й метки:
   //    джерело — VWAP, поверх нього фільтр RSI.
   {
      if(!InpVWAPEnabled)
         return;
      // власний VWAP поточного бара (оновлюється в OnCalculate на кожному тіку)
      if(i >= ArraySize(VwapBuf) || VwapBuf[i] == EMPTY_VALUE)
         return;

      preBuy = false; preSell = false;
      double devPt = (c[i] - VwapBuf[i]) / _Point;
      if(InpVWAPMode == VWAP_TREND)
      {
         preBuy  = (devPt >=  InpVWAPDist);
         preSell = (devPt <= -InpVWAPDist);
      }
      else if(InpVWAPMode == VWAP_CONTRA)
      {
         preBuy  = (devPt <= -InpVWAPDist);
         preSell = (devPt >=  InpVWAPDist);
      }
      else
      {
         bool far = (MathAbs(devPt) >= InpVWAPDist);
         preBuy  = far;
         preSell = far;
      }
      if(!preBuy && !preSell)
         return;

      if(InpRSIEnabled)
      {
         if(i - offRsiT < 1)
            return;
         double rNow  = rsi[i - offRsiT];
         double rPrev = rsi[i - offRsiT - 1];
         if(!MathIsValidNumber(rNow) || !MathIsValidNumber(rPrev))
            return;

         bool inBuy   = (rNow  < InpRSIMixB);
         bool wasBuy  = (rPrev < InpRSIMixB);
         bool inSell  = (rNow  > InpRSIMixA);
         bool wasSell = (rPrev > InpRSIMixA);

         bool rsiBuy, rsiSell;
         if(InpRSICrossOnly)
         {
            rsiBuy  = inBuy  && !wasBuy;
            rsiSell = inSell && !wasSell;
         }
         else
         {
            rsiBuy  = inBuy;
            rsiSell = inSell;
         }
         if(InpRSIExitSignal)
         {
            if(!inBuy  && wasBuy)  rsiBuy  = true;
            if(!inSell && wasSell) rsiSell = true;
         }
         preBuy  = preBuy  && rsiBuy;
         preSell = preSell && rsiSell;
      }
      // пауза між метками — як у OnCalculate (InpCooldown)
      bool buyCool = true, sellCool = true;
      for(int j = 1; j <= InpCooldown && (i - j) >= 0; j++)
      {
         if(BuyBuf[i - j] != EMPTY_VALUE)  buyCool  = false;
         if(SellBuf[i - j] != EMPTY_VALUE) sellCool = false;
      }
      preBuy  = preBuy && buyCool;         // той самий приоритет, що й у метках
      preSell = !preBuy && preSell && sellCool;
   }
   if(!preBuy && !preSell) return;

   //--- Pre-signal dot
   double price = preBuy ? l[i] - _Point * MathMax(0, InpArrowOffset)
                        : h[i] + _Point * MathMax(0, InpArrowOffset);
   string name  = preBuy ? g_dotUp : g_dotDn;
   color  dotClr = preBuy ? clrLime : clrRed;

   ObjectCreate(0, name, OBJ_ARROW, 0, barStart, price);
   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, 159);
   ObjectSetInteger(0, name, OBJPROP_COLOR, dotClr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, 2);

   if(!dotAlerted && barStart != lastDotBarTime)
   {
      // check if previous signal is a loss — paint it, save original color
      int prevSigBar = -1;
      bool prevIsBuy = false;
      int totalBars = ArraySize(BuyBuf);
      for(int b = totalBars - 2; b >= 0; b--)
      {
         if(BuyBuf[b] != EMPTY_VALUE)
         { prevSigBar = b; prevIsBuy = true; break; }
         if(SellBuf[b] != EMPTY_VALUE)
         { prevSigBar = b; prevIsBuy = false; break; }
      }

      if(prevSigBar >= 0 && prevSigBar + 1 < bars)
      {
         double entry = o[prevSigBar + 1];
         double target = InpStatTarget * _Point;
         bool hit = false;
         for(int b = prevSigBar + 1; b < bars; b++)
         {
            if(prevIsBuy && h[b] >= entry + target)  { hit = true; break; }
            if(!prevIsBuy && l[b] <= entry - target) { hit = true; break; }
         }
         if(!hit)
         {
            if(BuyBuf[prevSigBar] != EMPTY_VALUE)             g_prelossOrigClr = (int)BuyClrBuf[prevSigBar];
            else if(SellBuf[prevSigBar] != EMPTY_VALUE)       g_prelossOrigClr = (int)SellClrBuf[prevSigBar];
            g_prelossBar = prevSigBar;
            SetArrowColor(prevSigBar, 1);
         }
         else
            g_prelossBar = -1;
      }

      // алерту тут немає — він лише на появі трикутника (OnCalculate)
      dotAlerted     = true;
      lastDotBarTime = barStart;
   }
}


int GetSession(const datetime barTime)
{
   MqlDateTime dt;
   TimeToStruct(barTime, dt);
   int h = dt.hour;
   if(h >= 0  && h < 8)  return(0); // Asia
   if(h >= 8  && h < 16) return(1); // London
   if(h >= 16 && h < 24) return(2); // New York
   return(0);
}

void SetArrowColor(int bar, int clrIdx)
{
   if(BuyBuf[bar] != EMPTY_VALUE)
   {
      BuyClrBuf[bar] = clrIdx;
      ObjectSetInteger(0, TriName((datetime)TimeBuf[bar], true), OBJPROP_COLOR, BUY_CLR[clrIdx]);
   }
   if(SellBuf[bar] != EMPTY_VALUE)
   {
      SellClrBuf[bar] = clrIdx;
      ObjectSetInteger(0, TriName((datetime)TimeBuf[bar], false), OBJPROP_COLOR, SELL_CLR[clrIdx]);
   }
}

string TriName(const datetime t, const bool isBuy)
{
   return g_triPfx + IntegerToString((long)t) + (isBuy ? "b" : "s");
}

// Трикутник як у Spike.mq5: BUY ▲ під Low бара, SELL ▼ над High
void DrawTriangle(const datetime t, const bool isBuy, const double price, const int clrIdx)
{
   string name = TriName(t, isBuy);
   if(!ObjectCreate(0, name, OBJ_TEXT, 0, t, price)) return;
   ObjectSetString (0, name, OBJPROP_TEXT, ShortToString((ushort)(isBuy ? 0x25B2 : 0x25BC)));
   ObjectSetString (0, name, OBJPROP_FONT, "Arial");
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, TRI_SIZE);
   ObjectSetInteger(0, name, OBJPROP_COLOR, isBuy ? BUY_CLR[clrIdx] : SELL_CLR[clrIdx]);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, isBuy ? ANCHOR_UPPER : ANCHOR_LOWER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   ObjectSetString (0, name, OBJPROP_TOOLTIP, "otlet " + g_desc);   // чий трикутник
}

void UpdateStatsPanel(const int rates_total, const int barLimit, const int minStart,
                      const double &open[], const double &high[], const double &low[],
                      const datetime &time[])
{
   static bool s_needReset = false;

   int sigBars[];
   int sigDirs[];
   int sigSess[];
   int sigCount = 0;

   datetime cutoff = time[barLimit] - InpStatHours * 3600;

   for(int i = barLimit; i >= minStart; i--)
   {
      if(time[i] < cutoff) break;

      bool isBuy  = (BuyBuf[i]  != EMPTY_VALUE);
      bool isSell = (SellBuf[i] != EMPTY_VALUE);

      if(isBuy || isSell)
      {
         ArrayResize(sigBars, sigCount + 1);
         ArrayResize(sigDirs, sigCount + 1);
         ArrayResize(sigSess, sigCount + 1);
         sigBars[sigCount] = i;
         sigDirs[sigCount] = isBuy ? 1 : -1;
         sigSess[sigCount] = GetSession(time[i]);
         sigCount++;
      }
   }

   bool sigHit[];
   bool sigPullback[];
   bool sigSilver[];
   double sigMaxAdverse[]; // max adverse excursion for each signal
   ArrayResize(sigHit, sigCount);
   ArrayResize(sigPullback, sigCount);
   ArrayResize(sigSilver, sigCount);
   ArrayResize(sigMaxAdverse, sigCount);
   ArrayInitialize(sigPullback, false);
   ArrayInitialize(sigSilver, false);
   ArrayInitialize(sigMaxAdverse, 0);
   double target = InpStatTarget * _Point;
   double pullbackDist = InpStatPullback * _Point;

   int buyTotal = 0, buyHit = 0, buyMaxDD = 0;
   int sellTotal = 0, sellHit = 0, sellMaxDD = 0;
   int sessTotal[3] = {0, 0, 0};
   int sessHit[3]   = {0, 0, 0};
   int sessMaxDD[3] = {0, 0, 0};
   int hourTotal[24], hourHit[24], hourMaxDD[24];
   int hourBuyTotal[24], hourBuyHit[24], hourBuyDD[24];
   int hourSellTotal[24], hourSellHit[24], hourSellDD[24];
   double hourBuyMFE[24], hourSellMFE[24];
   double hourBuyMinMFE[24], hourBuyMaxMFE[24];
   double hourSellMinMFE[24], hourSellMaxMFE[24];
   double hourBuyMFEAll[24], hourSellMFEAll[24];
   double hourBuyMinAll[24], hourBuyMaxAll[24];
   double hourSellMinAll[24], hourSellMaxAll[24];
   ArrayInitialize(hourTotal, 0);
   ArrayInitialize(hourHit, 0);
   ArrayInitialize(hourMaxDD, 0);
   ArrayInitialize(hourBuyTotal, 0);
   ArrayInitialize(hourBuyHit, 0);
   ArrayInitialize(hourBuyDD, 0);
   ArrayInitialize(hourSellTotal, 0);
   ArrayInitialize(hourSellHit, 0);
   ArrayInitialize(hourSellDD, 0);
   ArrayInitialize(hourBuyMFE, 0);
   ArrayInitialize(hourSellMFE, 0);
   ArrayInitialize(hourBuyMinMFE, 999999);
   ArrayInitialize(hourBuyMaxMFE, 0);
   ArrayInitialize(hourSellMinMFE, 999999);
   ArrayInitialize(hourSellMaxMFE, 0);
   ArrayInitialize(hourBuyMFEAll, 0);
   ArrayInitialize(hourSellMFEAll, 0);
   ArrayInitialize(hourBuyMinAll, 999999);
   ArrayInitialize(hourBuyMaxAll, 0);
   ArrayInitialize(hourSellMinAll, 999999);
   ArrayInitialize(hourSellMaxAll, 0);
   int ddVals[], ddHrs[], ddDirs[], ddSesses[];
   int ddCount = 0;
   double mfeVals[];
   int mfeHrs[], mfeDirs[];
   int mfeCount = 0;
   double optMfe[];
   int optMae[], optHr[], optDir[];
   int optCount = 0;

   for(int s = 0; s < sigCount; s++)
   {
      int bar = sigBars[s];
      if(bar + 1 >= rates_total) { sigHit[s] = false; continue; }

      int nextSigBar = (s > 0) ? sigBars[s - 1] : rates_total - 1;
      double entry = open[bar + 1];
      int sess = sigSess[s];
      bool hit = false;
      int hitBar = -1;

      MqlDateTime mdt;
      TimeToStruct(time[bar], mdt);
      int hr = mdt.hour;

      if(sigDirs[s] == 1)
      {
         buyTotal++;
         sessTotal[sess]++;
         hourTotal[hr]++;
         hourBuyTotal[hr]++;
         double maxHi = entry;
         double maxHiAtHit = entry;
         double minLoBeforeHit = entry;
         for(int b = bar + 1; b <= nextSigBar && b < rates_total; b++)
         {
            if(high[b] > maxHi) maxHi = high[b];
            if(!hit)
            {
               if(low[b] < minLoBeforeHit) minLoBeforeHit = low[b];
               if(high[b] >= entry + target) { hit = true; hitBar = b; maxHiAtHit = maxHi; }
            }
         }
         if(hit && InpStatPullback > 0 && (entry - minLoBeforeHit) >= pullbackDist)
            sigPullback[s] = true;
         if(hit)
         {
            double fullBuyMfe = (maxHi - entry) / _Point;
            hourBuyMFEAll[hr] += fullBuyMfe;
            if(fullBuyMfe < hourBuyMinAll[hr]) hourBuyMinAll[hr] = fullBuyMfe;
            if(fullBuyMfe > hourBuyMaxAll[hr]) hourBuyMaxAll[hr] = fullBuyMfe;
            hourBuyMFE[hr] += fullBuyMfe;
            ArrayResize(mfeVals, mfeCount + 1);
            ArrayResize(mfeHrs, mfeCount + 1);
            ArrayResize(mfeDirs, mfeCount + 1);
            mfeVals[mfeCount] = fullBuyMfe;
            mfeHrs[mfeCount] = hr;
            mfeDirs[mfeCount] = 1;
            mfeCount++;
            double buyMfeAtHit = (maxHiAtHit - entry) / _Point;
            if(buyMfeAtHit < hourBuyMinMFE[hr]) hourBuyMinMFE[hr] = buyMfeAtHit;
            if(fullBuyMfe > hourBuyMaxMFE[hr]) hourBuyMaxMFE[hr] = fullBuyMfe;
            buyHit++; sessHit[sess]++; hourHit[hr]++; hourBuyHit[hr]++;
            double minLow = entry;
            for(int b = bar + 1; b <= hitBar; b++)
               if(low[b] < minLow) minLow = low[b];
            int dd = (int)MathRound((entry - minLow) / _Point);
            if(dd > buyMaxDD)        buyMaxDD = dd;
            if(dd > sessMaxDD[sess]) sessMaxDD[sess] = dd;
            if(dd > hourMaxDD[hr])   hourMaxDD[hr] = dd;
            if(dd > hourBuyDD[hr])   hourBuyDD[hr] = dd;
            ArrayResize(ddVals, ddCount + 1);
            ArrayResize(ddHrs, ddCount + 1);
            ArrayResize(ddDirs, ddCount + 1);
            ArrayResize(ddSesses, ddCount + 1);
            ddVals[ddCount] = dd; ddHrs[ddCount] = hr;
            ddDirs[ddCount] = 1;  ddSesses[ddCount] = sess;
            ddCount++;
         }
         double buyFullMfe = (maxHi - entry) / _Point;
         double buyMinLow = entry;
         for(int b = bar + 1; b <= nextSigBar && b < rates_total; b++)
            if(low[b] < buyMinLow) buyMinLow = low[b];
         int buyFullMae = (int)MathRound((entry - buyMinLow) / _Point);
         ArrayResize(optMfe, optCount + 1);
         ArrayResize(optMae, optCount + 1);
         ArrayResize(optHr, optCount + 1);
         ArrayResize(optDir, optCount + 1);
         optMfe[optCount] = buyFullMfe;
         optMae[optCount] = buyFullMae;
         optHr[optCount]  = hr;
         optDir[optCount] = 1;
         optCount++;
      }
      else
      {
         sellTotal++;
         sessTotal[sess]++;
         hourTotal[hr]++;
         hourSellTotal[hr]++;
         double minLo = entry;
         double minLoAtHit = entry;
         double maxHiBeforeHit = entry;
         for(int b = bar + 1; b <= nextSigBar && b < rates_total; b++)
         {
            if(low[b] < minLo) minLo = low[b];
            if(!hit)
            {
               if(high[b] > maxHiBeforeHit) maxHiBeforeHit = high[b];
               if(low[b] <= entry - target) { hit = true; hitBar = b; minLoAtHit = minLo; }
            }
         }
         if(hit && InpStatPullback > 0 && (maxHiBeforeHit - entry) >= pullbackDist)
            sigPullback[s] = true;
         if(hit)
         {
            double fullSellMfe = (entry - minLo) / _Point;
            hourSellMFEAll[hr] += fullSellMfe;
            if(fullSellMfe < hourSellMinAll[hr]) hourSellMinAll[hr] = fullSellMfe;
            if(fullSellMfe > hourSellMaxAll[hr]) hourSellMaxAll[hr] = fullSellMfe;
            hourSellMFE[hr] += fullSellMfe;
            ArrayResize(mfeVals, mfeCount + 1);
            ArrayResize(mfeHrs, mfeCount + 1);
            ArrayResize(mfeDirs, mfeCount + 1);
            mfeVals[mfeCount] = fullSellMfe;
            mfeHrs[mfeCount] = hr;
            mfeDirs[mfeCount] = -1;
            mfeCount++;
            double sellMfeAtHit = (entry - minLoAtHit) / _Point;
            if(sellMfeAtHit < hourSellMinMFE[hr]) hourSellMinMFE[hr] = sellMfeAtHit;
            if(fullSellMfe > hourSellMaxMFE[hr]) hourSellMaxMFE[hr] = fullSellMfe;
            sellHit++; sessHit[sess]++; hourHit[hr]++; hourSellHit[hr]++;
            double maxHigh = entry;
            for(int b = bar + 1; b <= hitBar; b++)
               if(high[b] > maxHigh) maxHigh = high[b];
            int dd = (int)MathRound((maxHigh - entry) / _Point);
            if(dd > sellMaxDD)       sellMaxDD = dd;
            if(dd > sessMaxDD[sess]) sessMaxDD[sess] = dd;
            if(dd > hourMaxDD[hr])   hourMaxDD[hr] = dd;
            if(dd > hourSellDD[hr])  hourSellDD[hr] = dd;
            ArrayResize(ddVals, ddCount + 1);
            ArrayResize(ddHrs, ddCount + 1);
            ArrayResize(ddDirs, ddCount + 1);
            ArrayResize(ddSesses, ddCount + 1);
            ddVals[ddCount] = dd; ddHrs[ddCount] = hr;
            ddDirs[ddCount] = -1; ddSesses[ddCount] = sess;
            ddCount++;
         }
         double sellFullMfe = (entry - minLo) / _Point;
         double sellMaxHigh = entry;
         for(int b = bar + 1; b <= nextSigBar && b < rates_total; b++)
            if(high[b] > sellMaxHigh) sellMaxHigh = high[b];
         int sellFullMae = (int)MathRound((sellMaxHigh - entry) / _Point);
         ArrayResize(optMfe, optCount + 1);
         ArrayResize(optMae, optCount + 1);
         ArrayResize(optHr, optCount + 1);
         ArrayResize(optDir, optCount + 1);
         optMfe[optCount] = sellFullMfe;
         optMae[optCount] = sellFullMae;
         optHr[optCount]  = hr;
         optDir[optCount] = -1;
         optCount++;
      }
      sigHit[s] = hit;

      // compute max adverse excursion for this signal (for P&L/SL calculation)
      if(sigDirs[s] == 1)
      {
         double minLoAll = entry;
         for(int b = bar + 1; b <= nextSigBar && b < rates_total; b++)
            if(low[b] < minLoAll) minLoAll = low[b];
         sigMaxAdverse[s] = (entry - minLoAll) / _Point;
      }
      else
      {
         double maxHiAll = entry;
         for(int b = bar + 1; b <= nextSigBar && b < rates_total; b++)
            if(high[b] > maxHiAll) maxHiAll = high[b];
         sigMaxAdverse[s] = (maxHiAll - entry) / _Point;
      }

      // Silver check: for misses, check extended range (InpLookAhead signals ahead)
      if(!hit && InpLookAhead > 1)
      {
         int extIdx = s - InpLookAhead;
         if(extIdx < 0) extIdx = 0;
         int extBar = (s > 0) ? sigBars[extIdx] : rates_total - 1;

         if(sigDirs[s] == 1)
         {
            double extMinLo = entry;
            bool extHit = false;
            for(int b = bar + 1; b <= extBar && b < rates_total; b++)
            {
               if(low[b] < extMinLo) extMinLo = low[b];
               if(high[b] >= entry + target) { extHit = true; break; }
            }
            if(extHit && (InpStatPullback == 0 || (entry - extMinLo) < pullbackDist))
               sigSilver[s] = true;
         }
         else
         {
            double extMaxHi = entry;
            bool extHit = false;
            for(int b = bar + 1; b <= extBar && b < rates_total; b++)
            {
               if(high[b] > extMaxHi) extMaxHi = high[b];
               if(low[b] <= entry - target) { extHit = true; break; }
            }
            if(extHit && (InpStatPullback == 0 || (extMaxHi - entry) < pullbackDist))
               sigSilver[s] = true;
         }
      }
   }



   //--- панель прибрана: чистимо її об'єкти, лишається лише блок зліва
   ObjectsDeleteAll(0, g_statPfx);
   ObjectDelete(0, g_toggleBtnName);
   ObjectDelete(0, g_pageBtnMain);
   ObjectDelete(0, g_pageBtnMove);
   ObjectDelete(0, g_pageBtnDD);
   ObjectDelete(0, g_pageBtnOpt);
   ObjectDelete(0, g_pageBtnLoss);

   s_needReset = true;

   for(int s = 0; s < sigCount; s++)
      SetArrowColor(sigBars[s], 0);
   for(int s = 1; s < sigCount; s++)
   {
      if(!sigHit[s])
      {
         if(sigSilver[s])
            SetArrowColor(sigBars[s], 3);
         else
            SetArrowColor(sigBars[s], 1);
      }
      else if(sigPullback[s])
         SetArrowColor(sigBars[s], 2);
   }

   //--- counters + P&L in top-left corner — тільки якщо ввімкнено InpStatShow і на графіку
   //    немає лічильників metka (вони в тому ж місці й налазили б один на одний)
   if(!InpStatShow || ObjectFind(0, g_metkaCounterObj) >= 0)
      ObjectsDeleteAll(0, g_curPfx);
   else
   {
      int cntProfit = 0, cntLoss = 0;
      double totalPL = 0;
      for(int s = 1; s < sigCount; s++)
      {
         int bar = sigBars[s];
         if(bar + 1 >= rates_total) continue;

         if(sigPullback[s])
         {
            // sienna: hit target but SL was touched first
            cntLoss++;
            double entry = open[bar + 1];
            double curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            double loss = sigDirs[s] == 1 ? (entry - curPrice) / _Point : (curPrice - entry) / _Point;
            totalPL -= loss;
         }
         else if(sigHit[s] || sigSilver[s])
         {
            cntProfit++;
            totalPL += InpStatTarget;
         }
         else
         {
            cntLoss++;
            double entry = open[bar + 1];
            double curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            double loss = sigDirs[s] == 1 ? (entry - curPrice) / _Point
                                          : (curPrice - entry) / _Point;
            totalPL -= loss;
         }
      }

      // кожен наступний екземпляр — своєю колонкою правіше
      int x = 15 + (g_slot - 1) * PANEL_STEP;

      // line 0: чиї це лічильники — налаштування екземпляра
      string nm0 = g_curPfx + "Head";
      ObjectDelete(0, nm0); ObjectCreate(0, nm0, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nm0, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nm0, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nm0, OBJPROP_YDISTANCE, 30);
      ObjectSetString(0, nm0, OBJPROP_TEXT, (g_statHidden ? "[+] " : "[-] ") + "otlet: " + g_desc);
      ObjectSetString(0, nm0, OBJPROP_TOOLTIP, g_statHidden ? "Клік — показати статистику"
                                                             : "Клік — сховати статистику");
      ObjectSetString(0, nm0, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nm0, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nm0, OBJPROP_COLOR, clrDimGray);
      ObjectSetInteger(0, nm0, OBJPROP_SELECTABLE, false);

      // line 1: profit count
      string nm1 = g_curPfx + "Count1";
      ObjectDelete(0, nm1); ObjectCreate(0, nm1, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nm1, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nm1, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nm1, OBJPROP_YDISTANCE, 52);
      ObjectSetString(0, nm1, OBJPROP_TEXT, StringFormat("Profit: %d", cntProfit));
      ObjectSetString(0, nm1, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nm1, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nm1, OBJPROP_COLOR, clrBlack);
      ObjectSetInteger(0, nm1, OBJPROP_SELECTABLE, false);

      // line 2: loss count
      string nm2 = g_curPfx + "Count2";
      ObjectDelete(0, nm2); ObjectCreate(0, nm2, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nm2, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nm2, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nm2, OBJPROP_YDISTANCE, 74);
      ObjectSetString(0, nm2, OBJPROP_TEXT, StringFormat("Loss:   %d", cntLoss));
      ObjectSetString(0, nm2, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nm2, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nm2, OBJPROP_COLOR, clrBlack);
      ObjectSetInteger(0, nm2, OBJPROP_SELECTABLE, false);

      // line 3: P&L (no SL cap)
      string nm3 = g_curPfx + "PL";
      ObjectDelete(0, nm3); ObjectCreate(0, nm3, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nm3, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nm3, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nm3, OBJPROP_YDISTANCE, 96);
      ObjectSetString(0, nm3, OBJPROP_TEXT, StringFormat("P&L:    %+.0f pt", totalPL));
      ObjectSetString(0, nm3, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nm3, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nm3, OBJPROP_COLOR, clrBlack);
      ObjectSetInteger(0, nm3, OBJPROP_SELECTABLE, false);

      // line 4: P&L with SL cap (InpStatPullback)
      double totalPLSL = 0;
      if(InpStatPullback > 0)
      {
         for(int s = 1; s < sigCount; s++)
         {
            int bar = sigBars[s];
            if(bar + 1 >= rates_total) continue;
            if(sigPullback[s])
               totalPLSL -= InpStatPullback; // sienna: SL hit before target
            else if(sigHit[s] || sigSilver[s])
               totalPLSL += InpStatTarget;
            else
            {
               // black: use actual MAE if it didn't reach SL, else full SL
               int bar = sigBars[s];
               if(bar + 1 >= rates_total) continue;
               double mae = sigMaxAdverse[s];
               if(mae >= InpStatPullback)
                  totalPLSL -= InpStatPullback;
               else
               {
                  // didn't reach SL yet — use current price distance
                  double entry = open[bar + 1];
                  double curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
                  double loss = sigDirs[s] == 1 ? (entry - curPrice) / _Point
                                                : (curPrice - entry) / _Point;
                  totalPLSL -= MathMax(0, loss);
               }
            }
         }
      }
      string nm4 = g_curPfx + "PLSL";
      ObjectDelete(0, nm4); ObjectCreate(0, nm4, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nm4, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nm4, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nm4, OBJPROP_YDISTANCE, 118);
      ObjectSetString(0, nm4, OBJPROP_TEXT, InpStatPullback > 0
         ? StringFormat("P&L/SL: %+.0f pt", totalPLSL)
         : "P&L/SL: --");
      ObjectSetString(0, nm4, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nm4, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nm4, OBJPROP_COLOR, clrBlack);
      ObjectSetInteger(0, nm4, OBJPROP_SELECTABLE, false);

      // dollar rows
      double ptToUsd = InpLot / 100.0;
      double usdPL   = totalPL   * ptToUsd;
      double usdPLSL = totalPLSL * ptToUsd;
      double balPL   = InpDeposit + usdPL;
      double balPLSL = InpDeposit + usdPLSL;

      // find max daily drawdown
      double maxDayDD = 0;
      string maxDayStr = "--";
      {
         // collect unique days
         int dayKeys[]; int dayCnt2 = 0;
         for(int s = 1; s < sigCount; s++)
         {
            MqlDateTime mdtd; TimeToStruct(time[sigBars[s]], mdtd);
            int dk = mdtd.year*10000 + mdtd.mon*100 + mdtd.day;
            bool found = false;
            for(int d = 0; d < dayCnt2; d++) if(dayKeys[d] == dk) { found = true; break; }
            if(!found) { ArrayResize(dayKeys, dayCnt2+1); dayKeys[dayCnt2++] = dk; }
         }
         // Для кожного дня: просадка вимірюється від РІВНЯ НА ПОЧАТОК ДНЯ (cum=0),
         // а не від піку. Тобто фіксуємо, наскільки cum опускався нижче старту дня.
         // Збитки — по стопу/історичному MAE (НЕ по поточній ціні).
         for(int d = dayCnt2 - 1; d >= 0; d--)
         {
            int dk = dayKeys[d];
            double cum = 0;
            // walk signals chronologically (sigBars stored newest first, so reverse)
            for(int s = sigCount - 1; s >= 1; s--)
            {
               MqlDateTime mdtd; TimeToStruct(time[sigBars[s]], mdtd);
               int sk = mdtd.year*10000 + mdtd.mon*100 + mdtd.day;
               if(sk != dk) continue;
               if(sigBars[s]+1 >= rates_total) continue;
               if(sigPullback[s])
                  cum -= InpStatPullback;
               else if(sigHit[s] || sigSilver[s])
                  cum += InpStatTarget;
               else
               {
                  double mae2 = sigMaxAdverse[s];
                  if(InpStatPullback > 0 && mae2 >= InpStatPullback)
                     cum -= InpStatPullback;
                  else
                     cum -= mae2;
               }
               // просадка = наскільки cum нижче старту дня (0); відновлення її не зменшує
               double drawdown = -cum;
               if(drawdown > 0)
               {
                  double dd = drawdown * ptToUsd / InpDeposit * 100.0;
                  if(dd > maxDayDD)
                  {
                     maxDayDD = dd;
                     int yr = dk/10000, mn = (dk%10000)/100, dy = dk%100;
                     maxDayStr = StringFormat("%02d.%02d.%d", dy, mn, yr);
                  }
               }
            }
         }
      }

      string nmD1 = g_curPfx + "USD1";
      ObjectDelete(0, nmD1); ObjectCreate(0, nmD1, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nmD1, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nmD1, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nmD1, OBJPROP_YDISTANCE, 140);
      ObjectSetString(0, nmD1, OBJPROP_TEXT, StringFormat("$P&L:   %+.2f$  (%.2f$)", usdPL, balPL));
      ObjectSetString(0, nmD1, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nmD1, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nmD1, OBJPROP_COLOR, clrBlack);
      ObjectSetInteger(0, nmD1, OBJPROP_SELECTABLE, false);

      string nmD2 = g_curPfx + "USD2";
      ObjectDelete(0, nmD2); ObjectCreate(0, nmD2, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nmD2, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nmD2, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nmD2, OBJPROP_YDISTANCE, 162);
      ObjectSetString(0, nmD2, OBJPROP_TEXT, StringFormat("$SL:    %+.2f$  (%.2f$)", usdPLSL, balPLSL));
      ObjectSetString(0, nmD2, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nmD2, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nmD2, OBJPROP_COLOR, clrBlack);
      ObjectSetInteger(0, nmD2, OBJPROP_SELECTABLE, false);

      string nmD3 = g_curPfx + "DD";
      ObjectDelete(0, nmD3); ObjectCreate(0, nmD3, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nmD3, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nmD3, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, nmD3, OBJPROP_YDISTANCE, 184);
      ObjectSetString(0, nmD3, OBJPROP_TEXT, StringFormat("MaxDD:  %.1f%% (%s)", maxDayDD, maxDayStr));
      ObjectSetString(0, nmD3, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, nmD3, OBJPROP_FONTSIZE, 10);
      ObjectSetInteger(0, nmD3, OBJPROP_COLOR, maxDayDD >= 4.0 ? clrRed : clrBlack);
      ObjectSetInteger(0, nmD3, OBJPROP_SELECTABLE, false);

      // згорнуто кліком по заголовку — лишається тільки він
      if(g_statHidden)
         for(int k = ObjectsTotal(0) - 1; k >= 0; k--)
         {
            string nm = ObjectName(0, k);
            if(StringFind(nm, g_curPfx) == 0 && nm != nm0)
               ObjectDelete(0, nm);
         }
   }


   ChartRedraw(0);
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
   int minStart = MathMax(50, InpRSIPeriod * 3);

   if(rates_total < minStart + 2)
      return(0);

   // УВАГА: CopyBuffer може віддати МЕНШЕ барів, ніж rates_total
   // (одразу після зміни ТФ або на першому відкритті графіка).
   // Тоді масив ЗСУНУТИЙ: елемент 0 — це не бар 0 графіка.
   // Індексувати його номером бара напряму — сміття на графіку.
   double rsi[];
   int nRsi = CopyBuffer(hRSI, 0, 0, rates_total, rsi);
   if(nRsi <= 0)
      return(0);                       // ще не готово — повторимо на наступному тіку
   int offRsi = rates_total - nRsi;    // зсув масиву відносно номерів барів

   //--- власний VWAP: денний якір VWAP_ANCHOR_HOUR, вага — тиковий об'єм.
   //    Накопичення інкрементне: перераховуємо лише останній бар і нові.
   {
      int vs = (prev_calculated == 0) ? 0 : prev_calculated - 1;
      for(int i = vs; i < rates_total; i++)
      {
         double tp = (high[i] + low[i] + close[i]) / 3.0;
         double v  = (double)(tick_volume[i] > 0 ? tick_volume[i] : 1);
         bool newSess = (i == 0) || (VwapSession(time[i]) != VwapSession(time[i - 1]));
         VwapPV[i]  = (newSess ? 0.0 : VwapPV[i - 1]) + tp * v;
         VwapV[i]   = (newSess ? 0.0 : VwapV[i - 1])  + v;
         VwapBuf[i] = VwapPV[i] / VwapV[i];
      }
   }

   for(int i = (prev_calculated == 0) ? 0 : prev_calculated - 1; i < rates_total; i++)
      TimeBuf[i] = (double)time[i];

   int barLimit = rates_total - 2;

   // reset signal GlobalVars at start of each new bar recalc
   // so EA doesn't trade on filtered-out signals
   if(prev_calculated > 0 && prev_calculated < rates_total)
      GlobalVariableSet(g_sigTime, 0);

   int start;
   if(prev_calculated == 0)
   {
      ArrayInitialize(BuyBuf,        EMPTY_VALUE);
      ArrayInitialize(SellBuf,       EMPTY_VALUE);
      ArrayInitialize(BuyClrBuf,        0);
      ArrayInitialize(SellClrBuf,       0);
      ObjectsDeleteAll(0, g_triPfx);
      start = minStart;
      if(lastAlertTime == 0)
         lastAlertTime = time[barLimit];   // на старті не алертимо вже наявну метку
   }
   else
      start = MathMax(prev_calculated - 2, minStart);

   for(int i = start; i <= barLimit; i++)
   {
      BuyBuf[i]        = EMPTY_VALUE;
      SellBuf[i]       = EMPTY_VALUE;
      BuyClrBuf[i]        = 0;
      SellClrBuf[i]       = 0;
      ObjectDelete(0, TriName(time[i], true));
      ObjectDelete(0, TriName(time[i], false));
   }

   //============================================================
   // RSI — ЄДИНЕ ДЖЕРЕЛО МЕТОК.
   //   BUY  : RSI нижче порога Б
   //   SELL : RSI вище порога A
   // InpRSICrossOnly : тільки бар входу в зону (інакше кожен бар у зоні)
   // InpRSIExitSignal: додатково метка на виході з зони
   // InpCooldown     : мін. дистанція між метками одного напрямку
   //============================================================
   {
      for(int i = start; i <= barLimit; i++)
      {
         if(BuyBuf[i] != EMPTY_VALUE || SellBuf[i] != EMPTY_VALUE)
            continue;

         if(!InpVWAPEnabled)
            continue;                            // VWAP вимкнено — меток немає

         //--- ДЖЕРЕЛО: відхилення від VWAP у пунктах
         bool mixBuy = false, mixSell = false;
         {
            double devPt = (close[i] - VwapBuf[i]) / _Point;   // + вище VWAP, - нижче
            if(InpVWAPMode == VWAP_TREND)
            {
               mixBuy  = (devPt >=  InpVWAPDist);          // високо над лінією
               mixSell = (devPt <= -InpVWAPDist);          // глибоко під нею
            }
            else if(InpVWAPMode == VWAP_CONTRA)
            {
               mixBuy  = (devPt <= -InpVWAPDist);
               mixSell = (devPt >=  InpVWAPDist);
            }
            else
            {
               bool far = (MathAbs(devPt) >= InpVWAPDist); // напрям вирішує RSI
               mixBuy  = far;
               mixSell = far;
            }
         }
         if(!mixBuy && !mixSell)
            continue;

         //--- ФІЛЬТР RSI поверх джерела (&&)
         if(InpRSIEnabled)
         {
            if(i - offRsi < 1)
               continue;
            double rNow  = rsi[i - offRsi];
            double rPrev = rsi[i - offRsi - 1];
            if(!MathIsValidNumber(rNow) || !MathIsValidNumber(rPrev))
               continue;

            bool inBuy   = (rNow  < InpRSIMixB);
            bool wasBuy  = (rPrev < InpRSIMixB);
            bool inSell  = (rNow  > InpRSIMixA);
            bool wasSell = (rPrev > InpRSIMixA);

            bool rsiBuy, rsiSell;
            if(InpRSICrossOnly)
            {
               rsiBuy  = inBuy  && !wasBuy;       // бар входу в зону
               rsiSell = inSell && !wasSell;
            }
            else
            {
               rsiBuy  = inBuy;                   // будь-який бар у зоні
               rsiSell = inSell;
            }
            if(InpRSIExitSignal)
            {
               if(!inBuy  && wasBuy)  rsiBuy  = true;
               if(!inSell && wasSell) rsiSell = true;
            }
            mixBuy  = mixBuy  && rsiBuy;
            mixSell = mixSell && rsiSell;
         }

         if(!mixBuy && !mixSell)
            continue;

         bool buyCool = true, sellCool = true;
         for(int j = 1; j <= InpCooldown && (i - j) >= 0; j++)
         {
            if(BuyBuf[i - j] != EMPTY_VALUE)  buyCool  = false;
            if(SellBuf[i - j] != EMPTY_VALUE) sellCool = false;
         }

         double mixOffset = _Point * MathMax(0, InpArrowOffset);
         if(mixBuy && buyCool)
            BuyBuf[i] = low[i] - mixOffset;
         else if(mixSell && sellCool)
            SellBuf[i] = high[i] + mixOffset;
      }
   }

   //--- очищаємо поточний бар
   BuyBuf[rates_total - 1]        = EMPTY_VALUE;
   SellBuf[rates_total - 1]       = EMPTY_VALUE;

   //--- трикутники на перерахованих барах; колір потім ставить UpdateStatsPanel
   for(int i = start; i <= barLimit; i++)
   {
      if(BuyBuf[i] != EMPTY_VALUE)
         DrawTriangle(time[i], true,  low[i],  (int)BuyClrBuf[i]);
      if(SellBuf[i] != EMPTY_VALUE)
         DrawTriangle(time[i], false, high[i], (int)SellClrBuf[i]);
   }

   //--- AUTHORITATIVE GlobalVar sync: signal is valid ONLY if visible arrow on barLimit.
   //    EA reads these vars; we MUST reset to 0 if filters removed the arrow,
   //    otherwise stale signals from previous bars/runs will trigger trades.
   {
      int sigDir = 0;
      if(BuyBuf[barLimit]       != EMPTY_VALUE) sigDir =  1;
      else if(SellBuf[barLimit] != EMPTY_VALUE) sigDir = -1;

      // CRITICAL: set Dir BEFORE Time. EA reads Time first; if Time is new
      // value, Dir is guaranteed new too. Avoids race where EA sees new Time
      // with stale Dir=0 → would treat as no signal and burn lastSignalTime.
      if(sigDir != 0)
      {
         GlobalVariableSet(g_sigDir,  (double)sigDir);
         GlobalVariableSet(g_sigTime, (double)time[barLimit]);
      }
      else
      {
         GlobalVariableSet(g_sigTime, 0);
         GlobalVariableSet(g_sigDir,  0);
      }
   }

   //--- алерт — лише коли трикутник з'явився на щойно закритому барі, раз на бар
   if(time[barLimit] > lastAlertTime)
   {
      int dir = 0;
      if(BuyBuf[barLimit] != EMPTY_VALUE)       dir =  1;
      else if(SellBuf[barLimit] != EMPTY_VALUE) dir = -1;
      if(dir != 0)
      {
         lastAlertTime = time[barLimit];
         string text = StringFormat("otlet %s | %s %s | %s", dir > 0 ? "BUY ▲" : "SELL ▼",
                                    _Symbol, EnumToString(_Period), g_desc);
         if(InpAlerts) Alert(text);
         if(InpPush)   SendNotification(text);
      }
   }

   //--- recalc probability label when a new arrow just formed on the previous bar
   int prevBar = barLimit;
   bool newArrow = (BuyBuf[prevBar] != EMPTY_VALUE || SellBuf[prevBar] != EMPTY_VALUE);
   if(newArrow && prev_calculated > 0 && prev_calculated < rates_total)
   {
      g_pageChanged = true;
      g_prelossBar = -1;
   }

   // при повному перерахунку теж проганяємо панель — інакше кольори
   // меток не будуть розставлені одразу після завантаження
   if(prev_calculated == 0)
      g_pageChanged = true;

   if(g_pageChanged)
   {
      g_pageChanged = false;
      UpdateStatsPanel(rates_total, barLimit, minStart, open, high, low, time);
   }

   return(rates_total);
}
//+------------------------------------------------------------------+
