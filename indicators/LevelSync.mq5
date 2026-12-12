//+------------------------------------------------------------------+
//|                                                    LevelSync.mq5 |
//| Синхронизация горизонтальных линий, нарисованных вручную, между  |
//| всеми графиками одного символа (группа = символ графика).        |
//| Ставится на любой один график группы и висит там. Пока висит:    |
//|  - линию добавили на любом графике группы -> появится на всех;   |
//|  - сдвинули / перекрасили / подписали -> так же станет везде;    |
//|  - удалили на любом графике -> удалится со всех.                 |
//| При установке объединяет линии всех графиков группы.             |
//| Для другого символа (EURUSD и т.п.) — поставить ещё один на      |
//| любой график того символа. Если в группе стоят два, работает     |
//| один, второй ждёт и подхватит, если первый снимут.               |
//| Линии программ (OBJPROP_HIDDEN = true) не трогает.               |
//+------------------------------------------------------------------+
#property version   "3.00"
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots 0

#define TIMER_MS   300           // как часто сверять графики группы
#define SHORTNAME  "LevelSync"

struct Level
  {
   string            name;
   double            price;
   long              clr;
   long              style;
   long              width;
   long              back;
   long              tf;
   string            text;
  };

Level g_levels[];   // линии группы на момент последней сверки
long  g_charts[];   // графики группы, на которые линии уже разложены
long  g_cur[];      // графики группы, открытые сейчас

//+------------------------------------------------------------------+
int OnInit()
  {
   IndicatorSetString(INDICATOR_SHORTNAME, SHORTNAME);
   if(!MQLInfoInteger(MQL_TESTER))
      EventSetMillisecondTimer(TIMER_MS);
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
  }

//+------------------------------------------------------------------+
// полная форма OnCalculate: с короткой (price[]) MT5 показывает лишнее поле «Применить к»
int OnCalculate(const int rates_total, const int prev_calculated,
                const datetime &time[], const double &open[], const double &high[],
                const double &low[], const double &close[], const long &tick_volume[],
                const long &volume[], const int &spread[])
  {
   return rates_total;
  }

//+------------------------------------------------------------------+
void OnTimer()
  {
   CollectCharts();

   if(!IAmActive())
     {
      // в группе уже работает другой LevelSync; если его снимут, начнём с объединения
      ArrayFree(g_levels);
      ArrayFree(g_charts);
      return;
     }

   // закрытые графики и графики, переключённые на другой символ, больше не учитываем
   for(int i = ArraySize(g_charts) - 1; i >= 0; i--)
      if(IndexOf(g_cur, g_charts[i]) < 0)
         RemoveChart(i);

   bool dirty = false;

   // 1. Известные линии: пропала с графика — удаляем со всех, изменилась — меняем на всех
   for(int i = ArraySize(g_levels) - 1; i >= 0; i--)
     {
      bool  missing = false, changed = false;
      Level now;
      for(int k = 0; k < ArraySize(g_charts) && !missing; k++)
        {
         Level lv;
         if(!ReadLevel(g_charts[k], g_levels[i].name, lv))
            missing = true;
         else
            if(!changed && !Same(lv, g_levels[i]))
              {
               now = lv;
               changed = true;
              }
        }
      if(missing)
        {
         for(int k = 0; k < ArraySize(g_cur); k++)
            ObjectDelete(g_cur[k], g_levels[i].name);
         RemoveLevel(i);
         dirty = true;
        }
      else
         if(changed)
           {
            g_levels[i] = now;
            WriteEverywhere(now);
            dirty = true;
           }
     }

   // 2. Новые линии на любом графике группы — на все графики группы
   for(int k = 0; k < ArraySize(g_cur); k++)
     {
      int n = ObjectsTotal(g_cur[k], 0, OBJ_HLINE);
      for(int j = 0; j < n; j++)
        {
         string name = ObjectName(g_cur[k], j, 0, OBJ_HLINE);
         if(name == "" || FindLevel(name) >= 0)
            continue;
         if(ObjectGetInteger(g_cur[k], name, OBJPROP_HIDDEN))
            continue;   // линия программы, а не ручная
         Level lv;
         if(!ReadLevel(g_cur[k], name, lv))
            continue;
         int m = ArraySize(g_levels);
         ArrayResize(g_levels, m + 1);
         g_levels[m] = lv;
         WriteEverywhere(lv);
         dirty = true;
        }
     }

   // 3. Только что открытые графики группы получают все линии
   for(int k = 0; k < ArraySize(g_cur); k++)
     {
      if(IndexOf(g_charts, g_cur[k]) >= 0)
         continue;
      for(int i = 0; i < ArraySize(g_levels); i++)
         WriteLevel(g_cur[k], g_levels[i]);
      int m = ArraySize(g_charts);
      ArrayResize(g_charts, m + 1);
      g_charts[m] = g_cur[k];
      dirty = true;
     }

   if(dirty)
      for(int k = 0; k < ArraySize(g_cur); k++)
         ChartRedraw(g_cur[k]);
  }

//+------------------------------------------------------------------+
//| Открытые графики нашего символа                                  |
//+------------------------------------------------------------------+
void CollectCharts()
  {
   ArrayResize(g_cur, 0);
   long c = ChartFirst();
   while(c >= 0)
     {
      if(ChartSymbol(c) == _Symbol)
        {
         int n = ArraySize(g_cur);
         ArrayResize(g_cur, n + 1);
         g_cur[n] = c;
        }
      c = ChartNext(c);
     }
  }

//+------------------------------------------------------------------+
//| В группе работает LevelSync на графике с наименьшим ID           |
//+------------------------------------------------------------------+
bool IAmActive()
  {
   long me = ChartID();
   for(int i = 0; i < ArraySize(g_cur); i++)
     {
      if(g_cur[i] >= me)
         continue;
      int n = ChartIndicatorsTotal(g_cur[i], 0);
      for(int j = 0; j < n; j++)
         if(ChartIndicatorName(g_cur[i], 0, j) == SHORTNAME)
            return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
bool ReadLevel(const long chart, const string name, Level &lv)
  {
   lv.name = name;
   if(!ObjectGetDouble(chart, name, OBJPROP_PRICE, 0, lv.price))
      return false;
   if(ObjectGetInteger(chart, name, OBJPROP_TYPE) != OBJ_HLINE)
      return false;
   lv.clr   = ObjectGetInteger(chart, name, OBJPROP_COLOR);
   lv.style = ObjectGetInteger(chart, name, OBJPROP_STYLE);
   lv.width = ObjectGetInteger(chart, name, OBJPROP_WIDTH);
   lv.back  = ObjectGetInteger(chart, name, OBJPROP_BACK);
   lv.tf    = ObjectGetInteger(chart, name, OBJPROP_TIMEFRAMES);
   lv.text  = ObjectGetString(chart, name, OBJPROP_TEXT);
   return true;
  }

//+------------------------------------------------------------------+
bool Same(const Level &a, const Level &b)
  {
   return MathAbs(a.price - b.price) < 1e-9 * MathMax(1.0, MathAbs(b.price))
          && a.clr == b.clr && a.style == b.style && a.width == b.width
          && a.back == b.back && a.tf == b.tf && a.text == b.text;
  }

//+------------------------------------------------------------------+
void WriteLevel(const long chart, const Level &lv)
  {
   if(ObjectFind(chart, lv.name) < 0)
      if(!ObjectCreate(chart, lv.name, OBJ_HLINE, 0, 0, lv.price))
         return;
   ObjectSetDouble(chart, lv.name, OBJPROP_PRICE, 0, lv.price);
   ObjectSetInteger(chart, lv.name, OBJPROP_COLOR, lv.clr);
   ObjectSetInteger(chart, lv.name, OBJPROP_STYLE, lv.style);
   ObjectSetInteger(chart, lv.name, OBJPROP_WIDTH, lv.width);
   ObjectSetInteger(chart, lv.name, OBJPROP_BACK, lv.back);
   ObjectSetInteger(chart, lv.name, OBJPROP_TIMEFRAMES, lv.tf);
   ObjectSetString(chart, lv.name, OBJPROP_TEXT, lv.text);
   // копия должна вести себя как ручная линия: видна в списке, двигается мышью
   ObjectSetInteger(chart, lv.name, OBJPROP_HIDDEN, false);
   ObjectSetInteger(chart, lv.name, OBJPROP_SELECTABLE, true);
  }

//+------------------------------------------------------------------+
void WriteEverywhere(const Level &lv)
  {
   for(int k = 0; k < ArraySize(g_cur); k++)
      WriteLevel(g_cur[k], lv);
  }

//+------------------------------------------------------------------+
int FindLevel(const string name)
  {
   for(int i = 0; i < ArraySize(g_levels); i++)
      if(g_levels[i].name == name)
         return i;
   return -1;
  }

//+------------------------------------------------------------------+
void RemoveLevel(const int i)
  {
   int last = ArraySize(g_levels) - 1;
   if(i != last)
      g_levels[i] = g_levels[last];
   ArrayResize(g_levels, last);
  }

//+------------------------------------------------------------------+
void RemoveChart(const int i)
  {
   int last = ArraySize(g_charts) - 1;
   if(i != last)
      g_charts[i] = g_charts[last];
   ArrayResize(g_charts, last);
  }

//+------------------------------------------------------------------+
int IndexOf(const long &arr[], const long v)
  {
   for(int i = 0; i < ArraySize(arr); i++)
      if(arr[i] == v)
         return i;
   return -1;
  }
//+------------------------------------------------------------------+
