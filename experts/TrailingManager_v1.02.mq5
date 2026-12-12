//+------------------------------------------------------------------+
//|                                       TrailingManager_v1.02.mq5  |
//|  Советник-помощник: сопровождает открытые сделки                 |
//|   - начальный SL / TP, если их нет                               |
//|   - перенос в безубыток                                          |
//|   - пошаговый трейлинг-стоп                                      |
//|   - перенос TP вместе со стопом (v1.01)                          |
//|   - v1.02: настраиваемое информационное окно (цвета, шрифт,      |
//|     положение, разделы, кнопка свернуть/развернуть)              |
//|  Сам сделки НЕ открывает.                                        |
//+------------------------------------------------------------------+
#property copyright "Trailing Manager"
#property version   "1.02"

#include <Trade\Trade.mqh>

enum ENUM_TP_MODE
{
   TP_NONE      = 0, // Не двигать TP
   TP_SAME_STEP = 1, // Сдвигать TP на ту же величину, что и SL
   TP_KEEP_DIST = 2  // Держать TP на фиксированном расстоянии от цены
};

//--- входные параметры
input group "Какие сделки сопровождать"
input bool   AllSymbols    = false;  // Все символы (иначе только символ графика)
input long   MagicFilter   = -1;     // Magic: -1 = любые, 0 = только ручные

input group "Трейлинг-стоп"
input bool   UseTrailing   = true;   // Включить трейлинг
input int    TrailStart    = 300;    // Начать трейлинг при прибыли, пунктов
input int    TrailDistance = 300;    // Расстояние стопа от цены, пунктов
input int    TrailStep     = 100;    // Шаг переноса стопа, пунктов

input group "Перенос тейк-профита вместе со стопом"
input ENUM_TP_MODE TPMode      = TP_SAME_STEP; // Режим переноса TP
input int          TPTrailDist = 500;          // Расстояние TP от цены, пунктов (режим «фикс. расстояние»)

input group "Безубыток"
input bool   UseBreakeven  = true;   // Включить безубыток
input int    BE_Trigger    = 200;    // Перенести SL в безубыток при прибыли, пунктов
input int    BE_Offset     = 20;     // Плюс к цене открытия, пунктов (спред/комиссия)

input group "Начальные SL / TP (если в сделке не стоят)"
input int    InitialSL     = 0;      // Начальный стоп, пунктов (0 = не ставить)
input int    InitialTP     = 0;      // Начальный тейк, пунктов (0 = не ставить)

input group "Информационное окно: содержимое"
input bool   ShowPanel       = true;  // Показывать окно
input bool   ShowHideButton  = true;  // Кнопка «свернуть / развернуть»
input bool   ShowAccount     = true;  // Раздел «Счёт» (баланс, средства, итог)
input bool   ShowSettings    = true;  // Раздел «Настройки» (параметры трейлинга)
input bool   ShowPositions   = true;  // Раздел «Сделки»
input bool   TwoLineTrades   = true;  // Сделка в две строки (подробно)
input bool   ShowNextStep    = true;  // Показывать цену следующего шага стопа

input group "Информационное окно: положение"
input ENUM_BASE_CORNER PanelCorner = CORNER_LEFT_LOWER; // Угол графика
input int    PanelX          = 10;    // Отступ от края по X, пикселей
input int    PanelY          = 25;    // Отступ от края по Y, пикселей
input int    PanelPadding    = 8;     // Внутренний отступ, пикселей
input double LineSpacing     = 1.25;  // Межстрочный интервал (1.0 = плотно)
input int    MinPanelWidth   = 0;     // Мин. ширина окна, пикселей (0 = по тексту)

input group "Информационное окно: шрифт"
input string FontName        = "Consolas"; // Шрифт (лучше моноширинный)
input int    FontSize        = 10;         // Размер шрифта
input string HeaderFontName  = "Consolas"; // Шрифт заголовков
input int    HeaderFontSize  = 11;         // Размер шрифта заголовков

input group "Информационное окно: цвета"
input color  ClrBackground   = C'25,25,35';   // Фон (clrNONE = без фона)
input color  ClrBorder       = C'70,70,90';   // Рамка
input color  ClrTitle        = clrGold;       // Заголовок окна
input color  ClrSection      = clrDeepSkyBlue;// Заголовки разделов
input color  ClrText         = clrWhite;      // Основной текст
input color  ClrMuted        = clrSilver;     // Второстепенный текст
input color  ClrProfit       = clrLimeGreen;  // Прибыль
input color  ClrLoss         = clrTomato;     // Убыток
input color  ClrTrailing     = clrAqua;       // Статус «трейлинг»
input color  ClrButton       = C'45,45,60';   // Фон кнопки
input color  ClrButtonText   = clrWhite;      // Текст кнопки

input group "Прочее"
input int    TimerMs       = 500;    // Проверка по таймеру, мс
input bool   LogChanges    = true;   // Писать изменения в журнал
input bool   PushOnMove    = false;  // Push на телефон при переносе стопа

CTrade trade;
const string PFX     = "TM_panel_";
const string BTN     = "TM_btn";
bool   g_visible     = true;
int    g_rowsDrawn   = 0;

//--- строки окна
string g_txt[];
color  g_clr[];
bool   g_hdr[];
int    g_n = 0;

void RowsReset() { g_n = 0; }
void Row(const string t, const color c, const bool header = false)
{
   ArrayResize(g_txt, g_n + 1);
   ArrayResize(g_clr, g_n + 1);
   ArrayResize(g_hdr, g_n + 1);
   g_txt[g_n] = t; g_clr[g_n] = c; g_hdr[g_n] = header;
   g_n++;
}

//+------------------------------------------------------------------+
int OnInit()
{
   if(TrailStep <= 0 && UseTrailing)
   {
      Print("Шаг трейлинга должен быть больше 0");
      return(INIT_PARAMETERS_INCORRECT);
   }
   trade.SetDeviationInPoints(50);
   g_visible = true;
   EventSetMillisecondTimer(MathMax(TimerMs, 100));
   Print("Trailing Manager v1.02 запущен: старт ", TrailStart, " пп, дистанция ", TrailDistance,
         " пп, шаг ", TrailStep, " пп");
   ProcessAll();
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   ObjectsDeleteAll(0, PFX);
   ObjectDelete(0, BTN);
   ChartRedraw();
}

void OnTick()  { ProcessAll(); }
void OnTimer() { ProcessAll(); }

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(id == CHARTEVENT_OBJECT_CLICK && sparam == BTN)
   {
      g_visible = !g_visible;
      ObjectSetInteger(0, BTN, OBJPROP_STATE, false);
      ProcessAll();
   }
}

//+------------------------------------------------------------------+
double NormPrice(const string sym, const double price)
{
   double tick   = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(tick > 0) return(NormalizeDouble(MathRound(price / tick) * tick, digits));
   return(NormalizeDouble(price, digits));
}

//+------------------------------------------------------------------+
//| Обработка одной позиции + строки для окна                        |
//+------------------------------------------------------------------+
void ProcessPosition(const ulong ticket, double &sumMoney, double &sumPts)
{
   string sym    = PositionGetString(POSITION_SYMBOL);
   long   type   = PositionGetInteger(POSITION_TYPE);
   double open   = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl     = PositionGetDouble(POSITION_SL);
   double tp     = PositionGetDouble(POSITION_TP);
   double vol    = PositionGetDouble(POSITION_VOLUME);
   double money  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   bool   isBuy  = (type == POSITION_TYPE_BUY);

   double pt     = SymbolInfoDouble(sym, SYMBOL_POINT);
   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double bid    = SymbolInfoDouble(sym, SYMBOL_BID);
   double ask    = SymbolInfoDouble(sym, SYMBOL_ASK);
   if(pt <= 0 || bid <= 0 || ask <= 0) return;

   double price     = isBuy ? bid : ask;
   double profitPts = isBuy ? (bid - open) / pt : (open - ask) / pt;
   double k         = isBuy ? 1.0 : -1.0;

   long   stopsLvl  = SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL);
   long   freezeLvl = SymbolInfoInteger(sym, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDist   = (MathMax(stopsLvl, freezeLvl) + 1) * pt;

   double newSL = sl, newTP = tp;
   string reason = "";

   //--- 1. Начальные SL / TP
   if(sl == 0 && InitialSL > 0) { newSL = open - k * InitialSL * pt; reason = "начальный SL"; }
   if(tp == 0 && InitialTP > 0) { newTP = open + k * InitialTP * pt; if(reason == "") reason = "начальный TP"; }

   //--- 2. Безубыток
   if(UseBreakeven && profitPts >= BE_Trigger)
   {
      double be = open + k * BE_Offset * pt;
      bool better = (newSL == 0) || (isBuy ? be > newSL : be < newSL);
      if(better) { newSL = be; reason = "безубыток"; }
   }

   //--- 3. Пошаговый трейлинг
   bool trailing = false;
   if(UseTrailing && profitPts >= TrailStart)
   {
      trailing = true;
      double cand = price - k * TrailDistance * pt;
      bool move = (newSL == 0) || (isBuy ? (cand >= newSL + TrailStep * pt)
                                         : (cand <= newSL - TrailStep * pt));
      if(move) { newSL = cand; reason = "трейлинг"; }
   }

   //--- 4. Ограничения брокера
   if(newSL != 0)
   {
      if(isBuy  && newSL > bid - minDist) newSL = bid - minDist;
      if(!isBuy && newSL < ask + minDist) newSL = ask + minDist;
      newSL = NormPrice(sym, newSL);
   }
   if(newTP != 0)
   {
      if(isBuy  && newTP < ask + minDist) newTP = 0;
      if(!isBuy && newTP > bid - minDist) newTP = 0;
      newTP = NormPrice(sym, newTP);
   }

   //--- 5. SL только в сторону прибыли
   bool slChanged = false;
   if(newSL != 0 && MathAbs(newSL - sl) >= pt / 2)
      slChanged = (sl == 0) || (isBuy ? (newSL > sl) : (newSL < sl));
   if(!slChanged) newSL = sl;

   //--- 6. TP вместе со стопом (только при шаге трейлинга)
   if(slChanged && reason == "трейлинг" && TPMode != TP_NONE)
   {
      double candTP = 0;
      if(TPMode == TP_SAME_STEP && sl != 0 && tp != 0) candTP = tp + (newSL - sl);
      if(TPMode == TP_KEEP_DIST && TPTrailDist > 0)    candTP = price + k * TPTrailDist * pt;
      if(candTP != 0)
      {
         candTP = NormPrice(sym, candTP);
         if(tp == 0 || (isBuy ? candTP > tp : candTP < tp)) newTP = candTP;
      }
   }
   bool tpChanged = (newTP != tp && newTP != 0);
   if(!tpChanged) newTP = tp;

   if(slChanged || tpChanged)
   {
      if(trade.PositionModify(ticket, newSL, newTP))
      {
         string msg = StringFormat("#%I64u %s %s: SL %s -> %s%s (%s, прибыль %+.0f пп)",
                                   ticket, sym, isBuy ? "BUY" : "SELL",
                                   DoubleToString(sl, digits), DoubleToString(newSL, digits),
                                   tpChanged ? ", TP " + DoubleToString(newTP, digits) : "",
                                   reason, profitPts);
         if(LogChanges) Print(msg);
         if(PushOnMove && slChanged) SendNotification(msg);
         sl = newSL; tp = newTP;
      }
      else if(LogChanges)
         PrintFormat("#%I64u: не удалось изменить SL/TP: %d %s", ticket,
                     trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }

   sumMoney += money;
   sumPts   += profitPts;

   //--- строки для окна
   if(!ShowPanel || !ShowPositions) return;

   string cur    = AccountInfoString(ACCOUNT_CURRENCY);
   color  pClr   = (profitPts >= 0) ? ClrProfit : ClrLoss;
   double lockPt = (sl == 0) ? 0 : k * (sl - open) / pt;
   string slTxt  = (sl == 0) ? "нет" : StringFormat("%s (%+.0f)", DoubleToString(sl, digits), lockPt);
   string tpTxt  = (tp == 0) ? "нет" : StringFormat("%s (%+.0f)", DoubleToString(tp, digits), k * (tp - open) / pt);

   // статус и следующий шаг
   string status;
   color  sClr = ClrMuted;
   double nextPx = 0;
   if(trailing)
   {
      status = "трейлинг"; sClr = ClrTrailing;
      if(sl != 0) nextPx = sl + k * (TrailStep + TrailDistance) * pt;
   }
   else if(sl != 0 && lockPt >= 0)
   {
      status = "безубыток"; sClr = ClrProfit;
      if(UseTrailing) nextPx = open + k * TrailStart * pt;
   }
   else
   {
      status = "ждёт";
      if(UseBreakeven && (sl == 0 || lockPt < 0)) nextPx = open + k * BE_Trigger * pt;
      else if(UseTrailing)                         nextPx = open + k * TrailStart * pt;
   }
   string nextTxt = (ShowNextStep && nextPx > 0) ? ", след. при " + DoubleToString(nextPx, digits) : "";

   if(TwoLineTrades)
   {
      Row(StringFormat("#%I64u %s %s %.2f  %s -> %s   %+.0f пп  %+.2f %s",
                       ticket, sym, isBuy ? "BUY" : "SELL", vol,
                       DoubleToString(open, digits), DoubleToString(price, digits),
                       profitPts, money, cur), pClr);
      Row(StringFormat("   SL %s   TP %s   | %s%s", slTxt, tpTxt, status, nextTxt), sClr);
   }
   else
      Row(StringFormat("#%I64u %s %s %.2f | %+.0f пп %+.2f | SL %s | TP %s | %s",
                       ticket, sym, isBuy ? "BUY" : "SELL", vol, profitPts, money,
                       slTxt, tpTxt, status), pClr);
}

//+------------------------------------------------------------------+
void ProcessAll()
{
   RowsReset();
   Row("TRAILING MANAGER v1.02", ClrTitle, true);

   int    cnt = 0;
   double sumMoney = 0, sumPts = 0;

   // раздел «Сделки» собираем во временный буфер, чтобы вывести после счёта
   int posStart = g_n;
   if(ShowPanel && ShowPositions) Row("Сделки", ClrSection, true);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(!AllSymbols && PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(MagicFilter >= 0 && PositionGetInteger(POSITION_MAGIC) != MagicFilter) continue;
      ProcessPosition(ticket, sumMoney, sumPts);
      cnt++;
   }
   if(ShowPanel && ShowPositions && cnt == 0) Row("Открытых сделок нет — жду", ClrMuted);

   if(!ShowPanel) { ObjectsDeleteAll(0, PFX); ObjectDelete(0, BTN); g_rowsDrawn = 0; return; }

   // разделы «Счёт» и «Настройки» вставляем перед «Сделками»
   string tmpT[]; color tmpC[]; bool tmpH[];
   int tail = g_n - posStart;
   ArrayResize(tmpT, tail); ArrayResize(tmpC, tail); ArrayResize(tmpH, tail);
   for(int j = 0; j < tail; j++) { tmpT[j] = g_txt[posStart + j]; tmpC[j] = g_clr[posStart + j]; tmpH[j] = g_hdr[posStart + j]; }
   g_n = posStart;

   if(ShowAccount)
   {
      string cur = AccountInfoString(ACCOUNT_CURRENCY);
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
      Row("Счёт", ClrSection, true);
      Row(StringFormat("Баланс %.2f %s   Средства %.2f %s", bal, cur, eq, cur), ClrText);
      Row(StringFormat("Сделок: %d   Итого: %+.2f %s  (%+.0f пп)", cnt, sumMoney, cur, sumPts),
          sumMoney >= 0 ? ClrProfit : ClrLoss);
      long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
      Row(StringFormat("%s  спред %d пп", _Symbol, (int)spr), ClrMuted);
   }

   if(ShowSettings)
   {
      Row("Настройки", ClrSection, true);
      if(UseTrailing)
         Row(StringFormat("Трейлинг: старт +%d, дистанция %d, шаг %d пп", TrailStart, TrailDistance, TrailStep), ClrMuted);
      else
         Row("Трейлинг: выключен", ClrMuted);
      if(UseBreakeven)
         Row(StringFormat("Безубыток: при +%d пп, стоп = открытие %+d пп", BE_Trigger, BE_Offset), ClrMuted);
      string tpm = (TPMode == TP_SAME_STEP) ? "сдвигается вместе со стопом"
                 : (TPMode == TP_KEEP_DIST) ? StringFormat("держится в %d пп от цены", TPTrailDist)
                 : "не двигается";
      Row("TP: " + tpm, ClrMuted);
   }

   for(int j = 0; j < tail; j++) Row(tmpT[j], tmpC[j], tmpH[j]);

   DrawPanel();
}

//+------------------------------------------------------------------+
//| Отрисовка окна                                                   |
//+------------------------------------------------------------------+
void SetLabel(const string nm, const string txt, const color c, const string font, const int size,
              const int x, const int y, const ENUM_ANCHOR_POINT anchor)
{
   if(ObjectFind(0, nm) < 0) ObjectCreate(0, nm, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, nm, OBJPROP_CORNER, PanelCorner);
   ObjectSetInteger(0, nm, OBJPROP_ANCHOR, anchor);
   ObjectSetInteger(0, nm, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, nm, OBJPROP_YDISTANCE, y);
   ObjectSetString (0, nm, OBJPROP_TEXT, txt);
   ObjectSetString (0, nm, OBJPROP_FONT, font);
   ObjectSetInteger(0, nm, OBJPROP_FONTSIZE, size);
   ObjectSetInteger(0, nm, OBJPROP_COLOR, c);
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN, true);
}

void DrawPanel()
{
   bool right  = (PanelCorner == CORNER_RIGHT_UPPER || PanelCorner == CORNER_RIGHT_LOWER);
   bool bottom = (PanelCorner == CORNER_LEFT_LOWER  || PanelCorner == CORNER_RIGHT_LOWER);

   //--- кнопка
   int btnW = 150, btnH = 20, gap = 0;
   if(ShowHideButton)
   {
      if(ObjectFind(0, BTN) < 0) ObjectCreate(0, BTN, OBJ_BUTTON, 0, 0, 0);
      ObjectSetInteger(0, BTN, OBJPROP_CORNER, PanelCorner);
      ObjectSetInteger(0, BTN, OBJPROP_XDISTANCE, right ? PanelX + btnW : PanelX);
      ObjectSetInteger(0, BTN, OBJPROP_YDISTANCE, bottom ? PanelY + btnH : PanelY);
      ObjectSetInteger(0, BTN, OBJPROP_XSIZE, btnW);
      ObjectSetInteger(0, BTN, OBJPROP_YSIZE, btnH);
      ObjectSetString (0, BTN, OBJPROP_TEXT, g_visible ? "Trailing: свернуть" : "Trailing: показать");
      ObjectSetString (0, BTN, OBJPROP_FONT, FontName);
      ObjectSetInteger(0, BTN, OBJPROP_FONTSIZE, MathMax(FontSize - 1, 7));
      ObjectSetInteger(0, BTN, OBJPROP_BGCOLOR, ClrButton);
      ObjectSetInteger(0, BTN, OBJPROP_COLOR, ClrButtonText);
      ObjectSetInteger(0, BTN, OBJPROP_BORDER_COLOR, ClrBorder);
      ObjectSetInteger(0, BTN, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, BTN, OBJPROP_HIDDEN, true);
      gap = btnH + 4;
   }
   else
      ObjectDelete(0, BTN);

   if(!g_visible)
   {
      ObjectsDeleteAll(0, PFX);
      g_rowsDrawn = 0;
      ChartRedraw();
      return;
   }

   //--- размеры
   int maxW = 0, totalH = 0;
   int hRow[], lhRow[];
   ArrayResize(hRow, g_n);
   ArrayResize(lhRow, g_n);
   for(int i = 0; i < g_n; i++)
   {
      uint w = 0, h = 0;
      if(g_hdr[i]) TextSetFont(HeaderFontName, -HeaderFontSize * 10);
      else         TextSetFont(FontName,       -FontSize * 10);
      TextGetSize(g_txt[i], w, h);
      if((int)w > maxW) maxW = (int)w;
      int lh = (int)MathMax(h, 1);
      lhRow[i] = lh;
      hRow[i]  = (int)MathRound(lh * MathMax(LineSpacing, 1.0));
      totalH += hRow[i];
   }
   int pad = PanelPadding;
   int w   = MathMax(maxW + pad * 2, MinPanelWidth);
   int h   = totalH + pad * 2;
   int x0  = PanelX;
   int y0  = PanelY + gap;

   //--- фон
   string bg = PFX + "bg";
   if(ClrBackground != clrNONE)
   {
      if(ObjectFind(0, bg) < 0) ObjectCreate(0, bg, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, bg, OBJPROP_CORNER, PanelCorner);
      ObjectSetInteger(0, bg, OBJPROP_XDISTANCE, right  ? x0 + w : x0);
      ObjectSetInteger(0, bg, OBJPROP_YDISTANCE, bottom ? y0 + h : y0);
      ObjectSetInteger(0, bg, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, bg, OBJPROP_YSIZE, h);
      ObjectSetInteger(0, bg, OBJPROP_BGCOLOR, ClrBackground);
      ObjectSetInteger(0, bg, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, bg, OBJPROP_COLOR, ClrBorder);
      ObjectSetInteger(0, bg, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, bg, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, bg, OBJPROP_HIDDEN, true);
   }
   else
      ObjectDelete(0, bg);

   //--- строки (текст всегда выровнен по левому краю окна)
   ENUM_ANCHOR_POINT anchor = bottom ? ANCHOR_LEFT_LOWER : ANCHOR_LEFT_UPPER;
   int xText = right ? x0 + w - pad : x0 + pad;
   int acc = 0;   // накопленная высота сверху
   for(int i = 0; i < g_n; i++)
   {
      int yTop = pad + acc;                        // отступ строки от верха окна
      // нижние углы: расстояние от низа графика до низа текста строки
      int y    = bottom ? y0 + h - yTop - lhRow[i] : y0 + yTop;
      SetLabel(PFX + IntegerToString(i), g_txt[i], g_clr[i],
               g_hdr[i] ? HeaderFontName : FontName,
               g_hdr[i] ? HeaderFontSize : FontSize,
               xText, y, anchor);
      acc += hRow[i];
   }
   for(int i = g_n; i < g_rowsDrawn; i++)
      ObjectDelete(0, PFX + IntegerToString(i));
   g_rowsDrawn = g_n;

   ChartRedraw();
}
//+------------------------------------------------------------------+
