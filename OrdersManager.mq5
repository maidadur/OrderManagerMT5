//+------------------------------------------------------------------+
//|                                              OrdersManager.mq5   |
//|                                    Advanced Orders Management EA  |
//+------------------------------------------------------------------+
#property copyright "TradeJ"
#property link      ""
#property version   "4.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>

//--- Inputs
input group "=== Lot Size Settings ==="
input double   InpDefaultLots   = 1.0;    // Default lot size
input double   InpDefaultStep   = 0.1;    // Default lot step
input double   InpMinLots       = 0.01;   // Minimum lots
input double   InpMaxLots       = 100.0;  // Maximum lots

input group "=== SL/TP Settings ==="
input int      InpDefaultSL     = 200;    // Default SL (points)
input int      InpDefaultTP1    = 400;    // Default TP1 (points)
input int      InpSLTPStep      = 10;     // SL/TP step (points)
input double   InpDefaultRR     = 1.0;    // Default RR (TP1 = SL * RR)
input double   InpRRStep        = 0.25;   // RR step

input group "=== Risk Settings ==="
input double   InpRiskPercent   = 1.0;    // Risk %
input double   InpRiskUSD       = 100.0;  // Risk USD
input int      InpLotMode       = 0;      // 0=Fixed 1=Risk% 2=RiskUSD
input double   InpCommissionPerLot = 0.0; // Commission per 1.0 lot, round-turn (USD)

input group "=== Panel Settings ==="
input int      InpPanelX        = 20;
input int      InpPanelY        = 20;
input color    InpBuyColor      = clrDodgerBlue;
input color    InpSellColor     = clrCrimson;
input color    InpPanelBg       = C'30,30,40';

input group "=== Risk Management ==="
input double   InpMaxDailyWin   = 500.0;  // Max daily win  (USD, 0=disabled)
input double   InpMaxDailyLoss  = 200.0;  // Max daily loss (USD, 0=disabled)
input int      InpMaxTradesPerDay = 0;    // Max trades per day (0=disabled)
input int      InpManualCloseDelaySec = 5; // Close manual trades after N sec when blocked

//--- Object name prefixes
#define PANEL_PREFIX   "OMP_"
#define LINE_PFX       "OML_"

//--- Chart line object names
#define SL_LINE_BUY    "OML_SL_LINE_BUY"
#define TP1_LINE_BUY   "OML_TP1_LINE_BUY"
#define SL_LINE_SELL   "OML_SL_LINE_SELL"
#define TP1_LINE_SELL  "OML_TP1_LINE_SELL"
#define SL_TXT_BUY     "OML_SL_TXT_BUY"
#define TP1_TXT_BUY    "OML_TP1_TXT_BUY"
#define SL_TXT_SELL    "OML_SL_TXT_SELL"
#define TP1_TXT_SELL   "OML_TP1_TXT_SELL"

//--- GlobalVariable keys for persistence across TF changes (per symbol)
#define GV_LOTS        "_OM_lots_"
#define GV_LOTSTEP     "_OM_step_"
#define GV_SL          "_OM_sl_"
#define GV_TP1         "_OM_tp1_"
#define GV_USERR       "_OM_urr_"
#define GV_RR          "_OM_rr_"
#define GV_RISKPCT     "_OM_rp_"
#define GV_RISKUSD     "_OM_ru_"
#define GV_LOTMODE     "_OM_lm_"
#define GV_PREVIEWBUY  "_OM_pb_"
#define GV_PREVIEWSELL "_OM_ps_"
#define GV_BLOCKEDDAY  "_OM_bd_"

//--- EA constants
#define EA_MAGIC       202600

//--- Panel dimensions
#define PANEL_W        390
#define PANEL_H        580
#define BTN_H          30
#define BTN_SM_H       24
#define MARGIN         6
#define EDIT_H         22

//--- Globals
CTrade        trade;
CPositionInfo posInfo;

double g_lots           = 0;
double g_lotStep        = 0;
int    g_sl_pts         = 0;
int    g_tp1_pts        = 0;
bool   g_useRR          = false;
double g_rr             = 1.0;
double g_riskPct        = 0;
double g_riskUSD        = 0;
int    g_lotMode        = 0;
bool   g_showPreviewBuy  = true;
bool   g_showPreviewSell = true;
bool   g_panelInit      = false;
bool   g_sl_active      = true;
bool   g_tp1_active     = true;
bool   g_minimized      = false;
int    g_be_offset      = 0;
bool   g_hasOpenBuy     = false;   // any open buy position on this symbol
bool   g_hasOpenSell    = false;   // any open sell position on this symbol
double g_dailyPnL       = 0;       // today's realised + floating P&L
int    g_dailyTradeCount = 0;      // today's opened trade count (whole account)
bool   g_tradingBlocked = false;   // blocked until next trading day
int    g_blockedDay     = 0;       // yyyymmdd of block day (0 = not blocked)
double g_lastBalance    = 0;       // last seen balance used to re-check blocked state
ulong  g_manualTickets[];          // manual/foreign tickets tracked while blocked
datetime g_manualSeenAt[];         // first seen time for tracked tickets

int FindManualTicketIndex(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_manualTickets); i++)
      if(g_manualTickets[i] == ticket)
         return i;
   return -1;
}

void RemoveManualTicketAt(int idx)
{
   int n = ArraySize(g_manualTickets);
   if(idx < 0 || idx >= n) return;
   for(int i = idx; i < n - 1; i++)
   {
      g_manualTickets[i] = g_manualTickets[i + 1];
      g_manualSeenAt[i]  = g_manualSeenAt[i + 1];
   }
   ArrayResize(g_manualTickets, n - 1);
   ArrayResize(g_manualSeenAt,  n - 1);
}

void ClearManualTicketTracking()
{
   ArrayResize(g_manualTickets, 0);
   ArrayResize(g_manualSeenAt,  0);
}

void CancelPendingOrdersOnSymbol()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      ENUM_ORDER_TYPE ot = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      if(ot == ORDER_TYPE_BUY || ot == ORDER_TYPE_SELL) continue;
      trade.OrderDelete(ticket);
   }
}

void EnforceBlockedTrading()
{
   if(!g_tradingBlocked)
   {
      ClearManualTicketTracking();
      return;
   }

   CancelPendingOrdersOnSymbol();

   datetime now = TimeCurrent();
   int grace = MathMax(0, InpManualCloseDelaySec);
   ulong toClose[];
   ArrayResize(toClose, 0);

   for(int i = 0; i < PositionsTotal(); i++)
   {
      if(!posInfo.SelectByIndex(i) || posInfo.Symbol() != _Symbol) continue;

      long magic = PositionGetInteger(POSITION_MAGIC);
      if(magic == EA_MAGIC) continue; // only police manual/foreign positions

      ulong ticket = posInfo.Ticket();
      int idx = FindManualTicketIndex(ticket);
      if(idx < 0)
      {
         int n = ArraySize(g_manualTickets);
         ArrayResize(g_manualTickets, n + 1);
         ArrayResize(g_manualSeenAt,  n + 1);
         g_manualTickets[n] = ticket;
         g_manualSeenAt[n]  = now;
         idx = n;
      }

      if(now - g_manualSeenAt[idx] >= grace)
      {
         int c = ArraySize(toClose);
         ArrayResize(toClose, c + 1);
         toClose[c] = ticket;
      }
   }

   for(int j = ArraySize(g_manualTickets) - 1; j >= 0; j--)
      if(!PositionSelectByTicket(g_manualTickets[j]))
         RemoveManualTicketAt(j);

   for(int k = 0; k < ArraySize(toClose); k++)
      trade.PositionClose(toClose[k]);
}

//+------------------------------------------------------------------+
//| Persist / restore globals via MT5 GlobalVariables               |
//+------------------------------------------------------------------+
void SaveGlobals()
{
   string s = _Symbol;
   GlobalVariableSet(GV_LOTS    + s, g_lots);
   GlobalVariableSet(GV_LOTSTEP + s, g_lotStep);
   GlobalVariableSet(GV_SL      + s, g_sl_pts);
   GlobalVariableSet(GV_TP1     + s, g_tp1_pts);
   GlobalVariableSet(GV_USERR   + s, g_useRR ? 1 : 0);
   GlobalVariableSet(GV_RR      + s, g_rr);
   GlobalVariableSet(GV_RISKPCT + s, g_riskPct);
   GlobalVariableSet(GV_RISKUSD + s, g_riskUSD);
   GlobalVariableSet(GV_LOTMODE + s, g_lotMode);
   GlobalVariableSet(GV_PREVIEWBUY  + s, g_showPreviewBuy  ? 1 : 0);
   GlobalVariableSet(GV_PREVIEWSELL + s, g_showPreviewSell ? 1 : 0);
   GlobalVariableSet(GV_BLOCKEDDAY  + s, g_blockedDay);
}

void RestoreGlobals()
{
   string s = _Symbol;
   if(GlobalVariableCheck(GV_LOTS    + s)) g_lots    = GlobalVariableGet(GV_LOTS    + s);
   if(GlobalVariableCheck(GV_LOTSTEP + s)) g_lotStep = GlobalVariableGet(GV_LOTSTEP + s);
   if(GlobalVariableCheck(GV_SL      + s)) g_sl_pts  = (int)GlobalVariableGet(GV_SL  + s);
   if(GlobalVariableCheck(GV_TP1     + s)) g_tp1_pts  = (int)GlobalVariableGet(GV_TP1 + s);
   if(GlobalVariableCheck(GV_USERR   + s)) g_useRR   = GlobalVariableGet(GV_USERR + s) != 0;
   if(GlobalVariableCheck(GV_RR      + s)) g_rr      = GlobalVariableGet(GV_RR + s);
   if(GlobalVariableCheck(GV_RISKPCT + s)) g_riskPct = GlobalVariableGet(GV_RISKPCT + s);
   if(GlobalVariableCheck(GV_RISKUSD + s)) g_riskUSD = GlobalVariableGet(GV_RISKUSD + s);
   if(GlobalVariableCheck(GV_LOTMODE + s)) g_lotMode = (int)GlobalVariableGet(GV_LOTMODE + s);
   if(GlobalVariableCheck(GV_PREVIEWBUY  + s)) g_showPreviewBuy  = GlobalVariableGet(GV_PREVIEWBUY  + s) != 0;
   if(GlobalVariableCheck(GV_PREVIEWSELL + s)) g_showPreviewSell = GlobalVariableGet(GV_PREVIEWSELL + s) != 0;
   if(GlobalVariableCheck(GV_BLOCKEDDAY  + s))
   {
      int savedKey = (int)GlobalVariableGet(GV_BLOCKEDDAY + s);
      if(savedKey > 0)
      {
         MqlDateTime dt;
         TimeToStruct(TimeCurrent(), dt);
         int todayKey = dt.year*10000 + dt.mon*100 + dt.day;
         if(savedKey == todayKey) { g_blockedDay = savedKey; g_tradingBlocked = true; }
      }
   }
}

//+------------------------------------------------------------------+
int OnInit()
{
   // Load defaults first, then override with saved values if present
   g_lots    = InpDefaultLots;
   g_lotStep = InpDefaultStep;
   g_sl_pts  = InpDefaultSL;
   g_tp1_pts = InpDefaultTP1;
   g_useRR   = false;
   g_rr      = InpDefaultRR;
   g_riskPct = InpRiskPercent;
   g_riskUSD = InpRiskUSD;
   g_lotMode = InpLotMode;

   RestoreGlobals();   // overrides defaults if saved values exist
   g_lastBalance = AccountInfoDouble(ACCOUNT_BALANCE);

   trade.SetExpertMagicNumber(EA_MAGIC);
   trade.SetDeviationInPoints(10);

   CheckOpenPositions();
   CreatePanel();
   UpdatePanel();
   UpdatePreviewLines();
   CheckRiskLimits();
   WriteStatusFlag(g_tradingBlocked);

   EventSetTimer(1);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   SaveGlobals();
   DeleteAllObjects();
   ChartRedraw();
}

void OnTimer()
{
   CheckOpenPositions();
   CheckRiskLimits();
   WriteStatusFlag(g_tradingBlocked);
   EnforceBlockedTrading();
   if(g_panelInit) { UpdatePnLLabels(); UpdateLiveLabels(); }
   if(g_showPreviewBuy || g_showPreviewSell) UpdatePreviewLines();
}

void OnTick()
{
   bool prevBuy  = g_hasOpenBuy;
   bool prevSell = g_hasOpenSell;
   CheckOpenPositions();
   CheckRiskLimits();
      EnforceBlockedTrading();
   // Refresh preview lines when position state changes or preview is active
   bool stateChanged = (prevBuy != g_hasOpenBuy || prevSell != g_hasOpenSell);
   if(stateChanged || g_showPreviewBuy || g_showPreviewSell) UpdatePreviewLines();
   if(g_panelInit) { UpdatePnLLabels(); UpdateLiveLabels(); }
}

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(id == CHARTEVENT_OBJECT_CLICK)   { HandleButtonClick(sparam); ChartRedraw(); }
   if(id == CHARTEVENT_OBJECT_ENDEDIT) { HandleEditEnd(sparam);     ChartRedraw(); }
}

//+------------------------------------------------------------------+
//| Check whether there are open positions on this symbol            |
//+------------------------------------------------------------------+
void CheckOpenPositions()
{
   g_hasOpenBuy  = false;
   g_hasOpenSell = false;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol)
      {
         if(posInfo.PositionType() == POSITION_TYPE_BUY)  g_hasOpenBuy  = true;
         if(posInfo.PositionType() == POSITION_TYPE_SELL) g_hasOpenSell = true;
      }
   }
}

//+------------------------------------------------------------------+
//| Helper: today's date as yyyymmdd integer                         |
//+------------------------------------------------------------------+
int DateKey()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return dt.year * 10000 + dt.mon * 100 + dt.day;
}

//+------------------------------------------------------------------+
//| Calculate today's total P&L across the whole account             |
//| (all symbols/charts share one daily limit, not per-symbol)       |
//+------------------------------------------------------------------+
double CalcDailyPnL()
{
   datetime dayStart = StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   double pnl = 0;
   if(HistorySelect(dayStart, TimeCurrent()))
   {
      for(int i = 0; i < HistoryDealsTotal(); i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         ENUM_DEAL_TYPE dtype = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket, DEAL_TYPE);
         if(dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL) continue; // skip balance/credit ops
         // sum every trade deal, not just closing ones — some brokers book the
         // full round-turn commission on the entry (IN) deal, not the exit
         pnl += HistoryDealGetDouble(ticket, DEAL_PROFIT)
              + HistoryDealGetDouble(ticket, DEAL_SWAP)
              + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
      }
   }
   return pnl;  // closed deals only — floating P&L does not trigger limits
}

//+------------------------------------------------------------------+
//| Count today's CLOSED trades (whole account, same scope as PnL).  |
//| Counting closes (not opens) means the limit trips only once a   |
//| trade is actually finished, not the instant it's opened — so the |
//| currently-open trade that reaches the limit still runs its own   |
//| course (SL/TP) before trading is blocked for the day.            |
//+------------------------------------------------------------------+
int CalcDailyTradeCount()
{
   datetime dayStart = StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   int count = 0;
   if(HistorySelect(dayStart, TimeCurrent()))
   {
      for(int i = 0; i < HistoryDealsTotal(); i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         ENUM_DEAL_TYPE dtype = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket, DEAL_TYPE);
         if(dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL) continue;
         ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
         if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) continue;
         count++;
      }
   }
   return count;
}

//+------------------------------------------------------------------+
//| Any EA-opened position still open (any symbol, account-wide)     |
//+------------------------------------------------------------------+
bool HasOpenEAPositions()
{
   for(int i = 0; i < PositionsTotal(); i++)
      if(posInfo.SelectByIndex(i) && PositionGetInteger(POSITION_MAGIC) == EA_MAGIC)
         return true;
   return false;
}

bool IsDailyLimitBreached()
{
   return (InpMaxDailyWin  > 0 && g_dailyPnL >=  InpMaxDailyWin)
       || (InpMaxDailyLoss > 0 && g_dailyPnL <= -InpMaxDailyLoss)
       || (InpMaxTradesPerDay > 0 && g_dailyTradeCount >= InpMaxTradesPerDay);
}

//+------------------------------------------------------------------+
//| Write block status to a shared file for an external watchdog     |
//| (Common\Files, so it survives EA removal/disable and is readable |
//| by any outside process without needing MT5 API access)           |
//+------------------------------------------------------------------+
#define STATUS_FLAG_FILE "OrdersManager_status.txt"

void WriteStatusFlag(bool blocked)
{
   int h = FileOpen(STATUS_FLAG_FILE, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h != INVALID_HANDLE)
   {
      FileWriteString(h, blocked ? "PROHIBITED" : "ALLOWED");
      FileClose(h);
   }
}

void ClearTradingBlock()
{
   g_tradingBlocked = false;
   g_blockedDay     = 0;
   GlobalVariableSet(GV_BLOCKEDDAY + _Symbol, 0);
   HideBlockOverlay();
   ClearManualTicketTracking();
}

//+------------------------------------------------------------------+
//| Remove the overlay objects without clearing the blocked state    |
//| (used while an EA position is still open, so the trade that hit  |
//| the limit isn't hidden behind a full-screen overlay)             |
//+------------------------------------------------------------------+
void HideBlockOverlay()
{
   DeleteObj(PANEL_PREFIX+"BLOCK_BG");
   DeleteObj(PANEL_PREFIX+"BLOCK_LBL1");
   DeleteObj(PANEL_PREFIX+"BLOCK_LBL2");
   DeleteObj(PANEL_PREFIX+"BLOCK_LBL3");
}

//+------------------------------------------------------------------+
//| Draw red block overlay covering the full chart                   |
//+------------------------------------------------------------------+
void ShowBlockOverlay()
{
   int px = 0, py = 0;
   int pw = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
   int ph = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
   int cx = px + pw / 2;
   int cy = py + ph / 2;
   CreateRect(PANEL_PREFIX+"BLOCK_BG", px, py, pw, ph, C'150,0,0', C'210,40,40');

   string reason = "";
   if(InpMaxDailyWin  > 0 && g_dailyPnL >=  InpMaxDailyWin)
      reason = "total win +" + DoubleToString(g_dailyPnL, 2) + "$ / limit $" + DoubleToString(InpMaxDailyWin, 2);
   if(InpMaxDailyLoss > 0 && g_dailyPnL <= -InpMaxDailyLoss)
      reason = "total loss " + DoubleToString(g_dailyPnL, 2) + "$ / limit -$" + DoubleToString(InpMaxDailyLoss, 2);
   if(InpMaxTradesPerDay > 0 && g_dailyTradeCount >= InpMaxTradesPerDay)
      reason = "trades today " + IntegerToString(g_dailyTradeCount) + " / limit " + IntegerToString(InpMaxTradesPerDay);

   CreateCenteredLabel(PANEL_PREFIX+"BLOCK_LBL1", cx, cy - 30, "TRADING PROHIBITED FOR TODAY", clrWhite,  11);
   CreateCenteredLabel(PANEL_PREFIX+"BLOCK_LBL2", cx, cy -  8, reason,                          clrYellow,  9);
   CreateCenteredLabel(PANEL_PREFIX+"BLOCK_LBL3", cx, cy + 14, "Resets at next trading day",    clrSilver,  8, "Arial");
   ChartRedraw();
}

//+------------------------------------------------------------------+
//| Update Day P&L label in the panel                               |
//+------------------------------------------------------------------+
void UpdateDailyPnLLabel()
{
   if(!g_panelInit) return;
   string pnlStr = (g_dailyPnL >= 0 ? "+" : "") + DoubleToString(g_dailyPnL, 2) + "$";
   string txt = "Day P&L (closed): " + pnlStr;
   if(InpMaxDailyWin  > 0) txt += "   Win lim: $"  + DoubleToString(InpMaxDailyWin,  0);
   if(InpMaxDailyLoss > 0) txt += "  Loss lim: -$" + DoubleToString(InpMaxDailyLoss, 0);
   if(InpMaxTradesPerDay > 0) txt += "  Trades: " + IntegerToString(g_dailyTradeCount) + "/" + IntegerToString(InpMaxTradesPerDay);
   color clr = g_dailyPnL > 0 ? clrLime : (g_dailyPnL < 0 ? clrOrangeRed : clrSilver);
   ObjectSetString(0,  PANEL_PREFIX+"DAILY_PNL", OBJPROP_TEXT,  txt);
   ObjectSetInteger(0, PANEL_PREFIX+"DAILY_PNL", OBJPROP_COLOR, clr);
}

//+------------------------------------------------------------------+
//| Check daily risk limits; block / unblock trading                 |
//+------------------------------------------------------------------+
void CheckRiskLimits()
{
   int today = DateKey();
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   bool balanceChanged = (balance != g_lastBalance);
   g_lastBalance = balance;

   // Unblock on new day
   if(g_tradingBlocked && today != g_blockedDay)
   {
      ClearTradingBlock();
      g_dailyPnL = CalcDailyPnL();
      g_dailyTradeCount = CalcDailyTradeCount();
      if(g_panelInit) { UpdateDailyPnLLabel(); UpdatePanel(); }
      ChartRedraw();
      return;
   }

   g_dailyPnL = CalcDailyPnL();
   g_dailyTradeCount = CalcDailyTradeCount();

   if(g_tradingBlocked)
   {
      if(balanceChanged && !IsDailyLimitBreached())
      {
         ClearTradingBlock();
         if(g_panelInit) { UpdateDailyPnLLabel(); UpdatePanel(); }
         ChartRedraw();
         return;
      }

      if(HasOpenEAPositions()) HideBlockOverlay(); else ShowBlockOverlay();
      return;
   }

   bool block = IsDailyLimitBreached();

   if(block)
   {
      g_tradingBlocked = true;
      g_blockedDay     = today;
      GlobalVariableSet(GV_BLOCKEDDAY + _Symbol, g_blockedDay);
      if(HasOpenEAPositions()) HideBlockOverlay(); else ShowBlockOverlay();
   }
   else
   {
      UpdateDailyPnLLabel();
   }
}

//+------------------------------------------------------------------+
//| Edit field commit                                                |
//+------------------------------------------------------------------+
void HandleEditEnd(const string name)
{
   string val = ObjectGetString(0, name, OBJPROP_TEXT);

   if(name == PANEL_PREFIX + "EDIT_LOTS")
   {
      double d = StringToDouble(val);
      if(d > 0) g_lots = NormalizeDouble(MathMax(InpMinLots, MathMin(InpMaxLots, d)), 2);
   }
   else if(name == PANEL_PREFIX + "EDIT_LOTSTEP")
   {
      double d = StringToDouble(val);
      if(d > 0) g_lotStep = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "EDIT_RISKPCT")
   {
      double d = StringToDouble(val);
      if(d > 0) { g_riskPct = d; if(g_lotMode == 1) RecalcLotsFromRisk(); }
   }
   else if(name == PANEL_PREFIX + "EDIT_RISKUSD")
   {
      double d = StringToDouble(val);
      if(d > 0) { g_riskUSD = d; if(g_lotMode == 2) RecalcLotsFromRisk(); }
   }
   else if(name == PANEL_PREFIX + "EDIT_SL")
   {
      int v = (int)StringToInteger(val);
      if(v > 0) { g_sl_pts = v; RecalcLotsFromRisk(); RecalcTPFromRR(); }
   }
   else if(name == PANEL_PREFIX + "EDIT_TP1")
   {
      int v = (int)StringToInteger(val);
      if(v >= 0 && !g_useRR) g_tp1_pts = v;
   }
   else if(name == PANEL_PREFIX + "EDIT_RR")
   {
      double d = StringToDouble(val);
      if(d >= 0) { g_rr = NormalizeDouble(d, 2); RecalcTPFromRR(); }
   }
   else if(name == PANEL_PREFIX + "EDIT_BE")
   {
      int v = (int)StringToInteger(val);
      if(v >= 0) g_be_offset = v;
   }

   SaveGlobals();
   UpdatePanel();
   UpdatePreviewLines();
}

//+------------------------------------------------------------------+
//| Button clicks                                                    |
//+------------------------------------------------------------------+
void HandleButtonClick(const string name)
{
   ObjectSetInteger(0, name, OBJPROP_STATE, false);

   // Minimize / maximize
   if(name == PANEL_PREFIX + "MINIMIZE")     { ToggleMinimize(); return; }

   // Lot size
   if(name == PANEL_PREFIX + "LOT_UP")       { ChangeLots( g_lotStep); RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "LOT_DOWN")     { ChangeLots(-g_lotStep); RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // Lot mode
   if(name == PANEL_PREFIX + "MODE_FIXED")   { g_lotMode = 0; SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "MODE_RISKPCT") { g_lotMode = 1; RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "MODE_RISKUSD") { g_lotMode = 2; RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // SL toggle + step buttons
   if(name == PANEL_PREFIX + "SL_TOGGLE")    { g_sl_active  = !g_sl_active;  UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "SL_UP")        { g_sl_pts  += InpSLTPStep; RecalcLotsFromRisk(); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "SL_DOWN")      { g_sl_pts   = MathMax(InpSLTPStep, g_sl_pts - InpSLTPStep); RecalcLotsFromRisk(); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // TP1 toggle + step buttons (disabled while Use RR drives TP1)
   if(name == PANEL_PREFIX + "TP1_TOGGLE")   { g_tp1_active = !g_tp1_active; UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "TP1_UP")       { if(!g_useRR) { g_tp1_pts += InpSLTPStep; SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); } return; }
   if(name == PANEL_PREFIX + "TP1_DOWN")     { if(!g_useRR) { g_tp1_pts  = MathMax(0, g_tp1_pts - InpSLTPStep); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); } return; }

   // Use RR toggle + step buttons
   if(name == PANEL_PREFIX + "RR_TOGGLE")    { g_useRR = !g_useRR; RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "RR_UP")        { g_rr = NormalizeDouble(g_rr + InpRRStep, 2); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "RR_DOWN")      { g_rr = NormalizeDouble(MathMax(0, g_rr - InpRRStep), 2); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // Preview toggles (separate BUY / SELL)
   if(name == PANEL_PREFIX + "PREVIEW_BUY")  { g_showPreviewBuy  = !g_showPreviewBuy;  SaveGlobals(); UpdatePreviewLines(); UpdatePanel(); return; }
   if(name == PANEL_PREFIX + "PREVIEW_SELL") { g_showPreviewSell = !g_showPreviewSell; SaveGlobals(); UpdatePreviewLines(); UpdatePanel(); return; }

   // One-click open
   if(name == PANEL_PREFIX + "BUY")          { ExecuteBuy();  return; }
   if(name == PANEL_PREFIX + "SELL")         { ExecuteSell(); return; }

   // One-click close
   if(name == PANEL_PREFIX + "CLOSE_ALL")    { CloseAll();           UpdatePnLLabels(); return; }
   if(name == PANEL_PREFIX + "CLOSE_BUY")    { CloseBuys();          UpdatePnLLabels(); return; }
   if(name == PANEL_PREFIX + "CLOSE_SELL")   { CloseSells();         UpdatePnLLabels(); return; }
   if(name == PANEL_PREFIX + "CLOSE_PROFIT") { CloseByProfit(true);  UpdatePnLLabels(); return; }
   if(name == PANEL_PREFIX + "CLOSE_LOSS")   { CloseByProfit(false); UpdatePnLLabels(); return; }

   // Break even
   if(name == PANEL_PREFIX + "BE_BUY")       { SetBreakEven(POSITION_TYPE_BUY);  return; }
   if(name == PANEL_PREFIX + "BE_SELL")      { SetBreakEven(POSITION_TYPE_SELL); return; }
   if(name == PANEL_PREFIX + "BE_EQ_SL")     { g_be_offset = g_sl_pts;   UpdatePanel(); return; }
   if(name == PANEL_PREFIX + "BE_EQ_TP1")    { g_be_offset = g_tp1_pts;  UpdatePanel(); return; }

}

//+------------------------------------------------------------------+
//| Trading helpers                                                  |
//+------------------------------------------------------------------+
void ChangeLots(double delta)
{
   g_lots = NormalizeDouble(g_lots + delta, 2);
   g_lots = MathMax(InpMinLots, MathMin(InpMaxLots, g_lots));
}

// isRisk=true (SL side): commission adds to the loss.
// isRisk=false (TP side): commission eats into the gain.
double CalcUSD(double lots, int pts, bool isRisk = true)
{
   if(lots <= 0 || pts <= 0) return 0;
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   if(ts == 0 || pt == 0) return 0;
   double usd        = lots * pts * (tv / ts * pt);
   double commission = lots * InpCommissionPerLot;
   return isRisk ? usd + commission : MathMax(usd - commission, 0);
}

double CalcMarginUSD(double lots)
{
   if(lots <= 0) return 0;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double margin = 0;
   if(!OrderCalcMargin(ORDER_TYPE_BUY, _Symbol, lots, ask, margin)) return 0;
   return margin;
}

void RecalcTPFromRR()
{
   if(!g_useRR) return;
   g_tp1_pts = (int)MathRound(g_sl_pts * g_rr);
}

void RecalcLotsFromRisk()
{
   if(g_lotMode == 0) return;
   double tv  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double ts  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double pt  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   double ls  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lmn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lmx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(ts == 0 || tv == 0 || g_sl_pts == 0) return;
   double risk = (g_lotMode == 1) ? bal * g_riskPct / 100.0 : g_riskUSD;
   double vpp  = tv / ts * pt;
   if(vpp == 0) return;
   double raw = risk / (g_sl_pts * vpp + InpCommissionPerLot);
   raw = MathFloor(raw / ls) * ls;
   raw = MathMax(lmn, MathMin(lmx, raw));
   raw = MathMax(InpMinLots, MathMin(InpMaxLots, raw));
   g_lots = NormalizeDouble(raw, 2);
}

void ExecuteBuy()
{
   if(g_tradingBlocked) return;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double pt  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double sl  = (g_sl_active  && g_sl_pts  > 0) ? ask - g_sl_pts  * pt : 0;
   double tp  = (g_tp1_active && g_tp1_pts > 0) ? ask + g_tp1_pts * pt : 0;
   trade.Buy(g_lots, _Symbol, ask, sl, tp, "OM Buy");
}

void ExecuteSell()
{
   if(g_tradingBlocked) return;
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double pt  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double sl  = (g_sl_active  && g_sl_pts  > 0) ? bid + g_sl_pts  * pt : 0;
   double tp  = (g_tp1_active && g_tp1_pts > 0) ? bid - g_tp1_pts * pt : 0;
   trade.Sell(g_lots, _Symbol, bid, sl, tp, "OM Sell");
}

void CloseAll()
{
   for(int i = PositionsTotal()-1; i >= 0; i--)
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol)
         trade.PositionClose(posInfo.Ticket());
}

void CloseBuys()
{
   for(int i = PositionsTotal()-1; i >= 0; i--)
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol && posInfo.PositionType() == POSITION_TYPE_BUY)
         trade.PositionClose(posInfo.Ticket());
}

void CloseSells()
{
   for(int i = PositionsTotal()-1; i >= 0; i--)
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol && posInfo.PositionType() == POSITION_TYPE_SELL)
         trade.PositionClose(posInfo.Ticket());
}

void CloseByProfit(bool profitOnly)
{
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol)
      {
         double p = posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
         if(profitOnly  && p > 0) trade.PositionClose(posInfo.Ticket());
         if(!profitOnly && p < 0) trade.PositionClose(posInfo.Ticket());
      }
   }
}

void SetBreakEven(ENUM_POSITION_TYPE type)
{
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol && posInfo.PositionType() == type)
      {
         double newSL = (type == POSITION_TYPE_BUY)
            ? posInfo.PriceOpen() + g_be_offset * pt
            : posInfo.PriceOpen() - g_be_offset * pt;
         trade.PositionModify(posInfo.Ticket(), newSL, posInfo.TakeProfit());
      }
   }
}

//+------------------------------------------------------------------+
//| Minimize / maximize                                              |
//+------------------------------------------------------------------+
void ToggleMinimize()
{
   g_minimized = !g_minimized;
   ObjectsDeleteAll(0, PANEL_PREFIX);
   CreatePanel();
   if(!g_minimized)
   {
      UpdatePanel();
      UpdatePreviewLines();
   }
   if(g_tradingBlocked && !HasOpenEAPositions()) ShowBlockOverlay();
}

//+------------------------------------------------------------------+
//| Chart preview lines                                              |
//+------------------------------------------------------------------+
void DrawLineWithUSD(string lineName, string txtName,
                     double price, color clr, ENUM_LINE_STYLE style, string lbl)
{
   if(ObjectFind(0, lineName) < 0) ObjectCreate(0, lineName, OBJ_HLINE, 0, 0, price);
   ObjectSetDouble(0, lineName, OBJPROP_PRICE, price);
   ObjectSetInteger(0, lineName, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, lineName, OBJPROP_STYLE, style);
   ObjectSetInteger(0, lineName, OBJPROP_WIDTH, 1);
   ObjectSetString(0, lineName, OBJPROP_TOOLTIP, lbl);
   ObjectSetInteger(0, lineName, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, lineName, OBJPROP_BACK, true);

   datetime t = (datetime)SeriesInfoInteger(_Symbol, PERIOD_CURRENT, SERIES_LASTBAR_DATE);
   if(ObjectFind(0, txtName) < 0) ObjectCreate(0, txtName, OBJ_TEXT, 0, t, price);
   ObjectSetInteger(0, txtName, OBJPROP_TIME,       t);
   ObjectSetDouble(0, txtName, OBJPROP_PRICE,       price);
   ObjectSetString(0, txtName, OBJPROP_TEXT,        "  " + lbl);
   ObjectSetInteger(0, txtName, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, txtName, OBJPROP_FONTSIZE,   8);
   ObjectSetString(0, txtName, OBJPROP_FONT,        "Arial Bold");
   ObjectSetInteger(0, txtName, OBJPROP_ANCHOR,     ANCHOR_LEFT);
   ObjectSetInteger(0, txtName, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, txtName, OBJPROP_BACK,       false);
}

void DeleteObj(string name) { if(ObjectFind(0, name) >= 0) ObjectDelete(0, name); }
void DeleteLinePair(string line, string txt) { DeleteObj(line); DeleteObj(txt); }

void UpdatePreviewLines()
{
   double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double pt   = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double rUSD = CalcUSD(g_lots, g_sl_pts);
   double t1   = CalcUSD(g_lots, g_tp1_pts, false);
   double rr1  = (rUSD > 0 && t1 > 0) ? t1 / rUSD : 0;

   // BUY lines: shown only when preview is ON, no open buy position, trading not blocked
   bool drawBuy = g_showPreviewBuy && !g_hasOpenBuy && !g_tradingBlocked;

   if(drawBuy && g_sl_active && g_sl_pts > 0)
      DrawLineWithUSD(SL_LINE_BUY, SL_TXT_BUY, ask - g_sl_pts*pt, clrRed, STYLE_DASH,
         "SL BUY  -$" + DoubleToString(rUSD,2) + "  [" + IntegerToString(g_sl_pts) + "pts]");
   else DeleteLinePair(SL_LINE_BUY, SL_TXT_BUY);

   if(drawBuy && g_tp1_active && g_tp1_pts > 0)
      DrawLineWithUSD(TP1_LINE_BUY, TP1_TXT_BUY, ask + g_tp1_pts*pt, clrLime, STYLE_DASH,
         "TP1 BUY  +$" + DoubleToString(t1,2) + "  " + DoubleToString(rr1,2) + "R  [" + IntegerToString(g_tp1_pts) + "pts]");
   else DeleteLinePair(TP1_LINE_BUY, TP1_TXT_BUY);

   // SELL lines: shown only when preview is ON, no open sell position, trading not blocked
   bool drawSell = g_showPreviewSell && !g_hasOpenSell && !g_tradingBlocked;

   if(drawSell && g_sl_active && g_sl_pts > 0)
      DrawLineWithUSD(SL_LINE_SELL, SL_TXT_SELL, bid + g_sl_pts*pt, clrOrangeRed, STYLE_DASH,
         "SL SELL  -$" + DoubleToString(rUSD,2) + "  [" + IntegerToString(g_sl_pts) + "pts]");
   else DeleteLinePair(SL_LINE_SELL, SL_TXT_SELL);

   if(drawSell && g_tp1_active && g_tp1_pts > 0)
      DrawLineWithUSD(TP1_LINE_SELL, TP1_TXT_SELL, bid - g_tp1_pts*pt, clrSpringGreen, STYLE_DASH,
         "TP1 SELL  +$" + DoubleToString(t1,2) + "  " + DoubleToString(rr1,2) + "R  [" + IntegerToString(g_tp1_pts) + "pts]");
   else DeleteLinePair(TP1_LINE_SELL, TP1_TXT_SELL);

   ChartRedraw();
}

void DeleteAllObjects()
{
   ObjectsDeleteAll(0, PANEL_PREFIX);
   ObjectsDeleteAll(0, LINE_PFX);
}

//+------------------------------------------------------------------+
//| GUI helpers                                                      |
//+------------------------------------------------------------------+
void CreateRect(string name, int x, int y, int w, int h, color bg, color border = clrNONE)
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE,  x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE,  y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE,       w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE,       h);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR,     bg);
   ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
   ObjectSetInteger(0, name, OBJPROP_COLOR,       border == clrNONE ? bg : border);
   ObjectSetInteger(0, name, OBJPROP_CORNER,      CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE,  false);
   ObjectSetInteger(0, name, OBJPROP_BACK,        false);
}

void CreateLabel(string name, int x, int y, string text, color clr, int fs = 9, string font = "Arial Bold")
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetString(0, name, OBJPROP_TEXT,        text);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   fs);
   ObjectSetString(0, name, OBJPROP_FONT,        font);
   ObjectSetInteger(0, name, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_BACK,       false);
}

void CreateCenteredLabel(string name, int cx, int y, string text, color clr, int fs, string font = "Arial Bold")
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE,  cx);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE,  y);
   ObjectSetString(0,  name, OBJPROP_TEXT,        text);
   ObjectSetInteger(0, name, OBJPROP_COLOR,       clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,    fs);
   ObjectSetString(0,  name, OBJPROP_FONT,        font);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR,      ANCHOR_CENTER);
   ObjectSetInteger(0, name, OBJPROP_CORNER,      CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE,  false);
   ObjectSetInteger(0, name, OBJPROP_BACK,        false);
}

void CreateButton(string name, int x, int y, int w, int h, string text,
                  color bg, color fg = clrWhite, int fs = 9, string font = "Arial Bold")
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_BUTTON, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE,      w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE,      h);
   ObjectSetString(0, name, OBJPROP_TEXT,        text);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR,    bg);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      fg);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   fs);
   ObjectSetString(0, name, OBJPROP_FONT,        font);
   ObjectSetInteger(0, name, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_STATE,      false);
}

void CreateEdit(string name, int x, int y, int w, int h, string text,
                color bg, color fg, color border, int fs = 9, string font = "Arial Bold")
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_EDIT, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE,   x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE,   y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE,        w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE,        h);
   ObjectSetString(0, name, OBJPROP_TEXT,          text);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR,      bg);
   ObjectSetInteger(0, name, OBJPROP_COLOR,        fg);
   ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, border);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,     fs);
   ObjectSetString(0, name, OBJPROP_FONT,          font);
   ObjectSetInteger(0, name, OBJPROP_CORNER,       CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE,   false);
   ObjectSetInteger(0, name, OBJPROP_READONLY,     false);
   ObjectSetInteger(0, name, OBJPROP_ALIGN,        ALIGN_CENTER);
}

//+------------------------------------------------------------------+
//| Panel creation                                                   |
//+------------------------------------------------------------------+
void CreatePanel()
{
   int px = InpPanelX;
   int py = InpPanelY;
   int pw = PANEL_W;
   int bgH = g_minimized ? 30 : PANEL_H;

   CreateRect(PANEL_PREFIX + "BG", px, py, pw, bgH, InpPanelBg, C'60,60,80');
   CreateRect(PANEL_PREFIX + "TITLE_BG", px, py, pw, 28, C'20,20,30', C'80,80,100');
   CreateLabel(PANEL_PREFIX + "TITLE", px + pw/2 - 90, py + 7, "ORDERS MANAGEMENT", clrWhite, 10);

   string minTxt = g_minimized ? "[+]" : "[-]";
   CreateButton(PANEL_PREFIX + "MINIMIZE", px + pw - MARGIN - 32, py + 2, 32, 24, minTxt, C'35,35,55', clrSilver, 10);

   if(g_minimized) { g_panelInit = false; ChartRedraw(); return; }

   CreatePanelBody(px, py, pw);
   g_panelInit = true;
   ChartRedraw();
}

void CreatePanelBody(int px, int py, int pw)
{
   int y = py + 34;

   // Layout constants for SL/TP rows
   int lblW  = 28;
   int btnW  = 26;
   int editW = 60;
   int togW  = 32;
   int togX  = px + pw - MARGIN - togW;
   int afterRow = px + MARGIN + lblW + btnW + 2 + editW + 2 + btnW + 4;

   //--- Lot mode buttons
   int modeW = (pw - 2*MARGIN) / 3;
   CreateButton(PANEL_PREFIX + "MODE_FIXED",   px+MARGIN,           y, modeW, BTN_SM_H, "LOT FIXED", C'20,80,180');
   CreateButton(PANEL_PREFIX + "MODE_RISKPCT", px+MARGIN+modeW,     y, modeW, BTN_SM_H, "RISK %",    C'30,50,30');
   CreateButton(PANEL_PREFIX + "MODE_RISKUSD", px+MARGIN+modeW*2,   y, modeW, BTN_SM_H, "RISK USD",  C'30,50,30');
   y += BTN_SM_H + MARGIN;

   //--- Lots row: [▼] [lots edit] [▲]  Step: [step edit]  [risk edit]
   int aW = 30; int eLotsW = 58; int eStepW = 48; int eRiskW = 58;
   CreateButton(PANEL_PREFIX + "LOT_DOWN",    px+MARGIN,                    y, aW, BTN_H, "▼", C'50,50,70', clrWhite, 11);
   CreateEdit(PANEL_PREFIX + "EDIT_LOTS",     px+MARGIN+aW+2,               y+4, eLotsW, EDIT_H,
              DoubleToString(g_lots,2), C'15,15,25', clrYellow, C'100,100,40', 10);
   CreateButton(PANEL_PREFIX + "LOT_UP",      px+MARGIN+aW+2+eLotsW+2,      y, aW, BTN_H, "▲", C'50,50,70', clrWhite, 11);
   // Step label + edit field
   int stepLblX = px+MARGIN+aW*2+eLotsW+10;
   CreateLabel(PANEL_PREFIX + "STEP_LBL",     stepLblX,                      y+10, "Step", clrSilver, 7, "Arial");
   CreateEdit(PANEL_PREFIX + "EDIT_LOTSTEP",  stepLblX+28,                   y+4, eStepW, EDIT_H,
              DoubleToString(g_lotStep,2), C'18,18,30', clrSilver, C'70,70,90', 9);
   // Risk edit (pushed off-screen when not active mode)
   int rxStart = stepLblX + 28 + eStepW + 4;
   CreateEdit(PANEL_PREFIX + "EDIT_RISKPCT",  rxStart, y+4, eRiskW, EDIT_H,
              DoubleToString(g_riskPct,2), C'10,25,10', clrLime, C'30,80,30', 9);
   CreateLabel(PANEL_PREFIX + "RISKPCT_LBL",  rxStart+eRiskW+2, y+10, "%", clrLime, 9, "Arial Bold");
   CreateEdit(PANEL_PREFIX + "EDIT_RISKUSD",  rxStart, y+4, eRiskW, EDIT_H,
              DoubleToString(g_riskUSD,2), C'10,25,25', clrAqua, C'20,80,80', 9);
   CreateLabel(PANEL_PREFIX + "RISKUSD_LBL",  rxStart+eRiskW+2, y+10, "$", clrAqua, 9, "Arial Bold");
   y += BTN_H + MARGIN;

   //--- Risk/Reward summary
   CreateLabel(PANEL_PREFIX + "RR_DISPLAY", px+MARGIN, y, "Risk: $---", clrSilver, 8, "Arial");
   y += 13 + MARGIN;

   //--- SL row
   CreateLabel(PANEL_PREFIX + "SL_LBL",    px+MARGIN,                            y+5, "SL",  clrOrangeRed, 9);
   CreateButton(PANEL_PREFIX + "SL_DOWN",  px+MARGIN+lblW,                       y, btnW, BTN_SM_H, "◄", C'70,15,15', clrWhite, 10);
   CreateEdit(PANEL_PREFIX + "EDIT_SL",    px+MARGIN+lblW+btnW+2,                y+1, editW, BTN_SM_H-2,
              IntegerToString(g_sl_pts), C'22,8,8', clrOrangeRed, C'110,35,35', 9);
   CreateButton(PANEL_PREFIX + "SL_UP",    px+MARGIN+lblW+btnW+2+editW+2,        y, btnW, BTN_SM_H, "►", C'70,15,15', clrWhite, 10);
   CreateLabel(PANEL_PREFIX + "SL_PT",     afterRow,                              y+5, "pt", clrSilver, 8, "Arial");
   CreateLabel(PANEL_PREFIX + "SL_PRICE",  afterRow+18,                           y+5, "",   clrOrangeRed, 7, "Arial");
   CreateButton(PANEL_PREFIX + "SL_TOGGLE",togX,                                  y, togW, BTN_SM_H, "ON", C'15,110,15', clrWhite, 8);
   y += BTN_SM_H + MARGIN - 2;

   //--- TP1 row
   CreateLabel(PANEL_PREFIX + "TP1_LBL",    px+MARGIN,                            y+5, "TP1", clrLime, 9);
   CreateButton(PANEL_PREFIX + "TP1_DOWN",  px+MARGIN+lblW,                       y, btnW, BTN_SM_H, "◄", C'10,55,10', clrWhite, 10);
   CreateEdit(PANEL_PREFIX + "EDIT_TP1",    px+MARGIN+lblW+btnW+2,                y+1, editW, BTN_SM_H-2,
              IntegerToString(g_tp1_pts), C'8,22,8', clrLime, C'25,80,25', 9);
   CreateButton(PANEL_PREFIX + "TP1_UP",    px+MARGIN+lblW+btnW+2+editW+2,        y, btnW, BTN_SM_H, "►", C'10,55,10', clrWhite, 10);
   CreateLabel(PANEL_PREFIX + "TP1_PT",     afterRow,                              y+5, "pt", clrSilver, 8, "Arial");
   CreateLabel(PANEL_PREFIX + "TP1_PRICE",  afterRow+18,                           y+5, "",   clrLime, 7, "Arial");
   CreateButton(PANEL_PREFIX + "TP1_TOGGLE",togX,                                  y, togW, BTN_SM_H, "ON", C'15,110,15', clrWhite, 8);
   y += BTN_SM_H + MARGIN - 2;

   //--- Use RR row (TP1 = SL * RR when active)
   CreateLabel(PANEL_PREFIX + "RR_LBL",    px+MARGIN,                            y+5, "RR",  clrAqua, 9);
   CreateButton(PANEL_PREFIX + "RR_DOWN",  px+MARGIN+lblW,                       y, btnW, BTN_SM_H, "◄", C'10,40,55', clrWhite, 10);
   CreateEdit(PANEL_PREFIX + "EDIT_RR",    px+MARGIN+lblW+btnW+2,                y+1, editW, BTN_SM_H-2,
              DoubleToString(g_rr,2), C'8,18,24', clrAqua, C'20,70,90', 9);
   CreateButton(PANEL_PREFIX + "RR_UP",    px+MARGIN+lblW+btnW+2+editW+2,        y, btnW, BTN_SM_H, "►", C'10,40,55', clrWhite, 10);
   CreateLabel(PANEL_PREFIX + "RR_INFO",   afterRow,                              y+5, "(TP1=SL*RR)", clrSilver, 7, "Arial");
   CreateButton(PANEL_PREFIX + "RR_TOGGLE",togX,                                  y, togW, BTN_SM_H, "ON", C'15,110,15', clrWhite, 8);
   y += BTN_SM_H + MARGIN;

   //--- Preview toggles: separate for BUY and SELL
   int halfW = (pw - MARGIN*3) / 2;
   CreateButton(PANEL_PREFIX + "PREVIEW_BUY",  px+MARGIN,          y, halfW, BTN_SM_H,
                "PREVIEW BUY  [ON]", C'20,60,100', clrWhite, 8);
   CreateButton(PANEL_PREFIX + "PREVIEW_SELL", px+MARGIN*2+halfW,  y, halfW, BTN_SM_H,
                "PREVIEW SELL  [ON]", C'80,20,20', clrWhite, 8);
   y += BTN_SM_H + MARGIN;

   //--- ONE CLICK OPEN
   CreateLabel(PANEL_PREFIX + "SEC2", px+MARGIN, y, "──── ONE CLICK OPEN ──────────────", C'80,80,100', 7, "Arial");
   y += 14;
   CreateButton(PANEL_PREFIX + "BUY",  px+MARGIN,          y, halfW, BTN_H*2, "BUY",  InpBuyColor,  clrWhite, 14);
   CreateButton(PANEL_PREFIX + "SELL", px+MARGIN*2+halfW,  y, halfW, BTN_H*2, "SELL", InpSellColor, clrWhite, 14);
   y += BTN_H*2 + 2;
   CreateLabel(PANEL_PREFIX + "BUY_PRICE",  px+MARGIN+4,          y, "", clrSilver, 7, "Arial");
   CreateLabel(PANEL_PREFIX + "SELL_PRICE", px+MARGIN*2+halfW+4,  y, "", clrSilver, 7, "Arial");
   y += 13 + MARGIN;

   //--- ONE CLICK CLOSE
   CreateLabel(PANEL_PREFIX + "SEC3", px+MARGIN, y, "──── ONE CLICK CLOSE ─────────────", C'80,80,100', 7, "Arial");
   y += 14;
   int thirdW = (pw - MARGIN*4) / 3;
   CreateButton(PANEL_PREFIX + "CLOSE_BUY",    px+MARGIN,             y, thirdW, BTN_H, "CLOSE BUY",   InpBuyColor,  clrWhite, 8);
   CreateButton(PANEL_PREFIX + "CLOSE_SELL",   px+MARGIN*2+thirdW,    y, thirdW, BTN_H, "CLOSE SELL",  InpSellColor, clrWhite, 8);
   CreateButton(PANEL_PREFIX + "CLOSE_ALL",    px+MARGIN*3+thirdW*2,  y, thirdW, BTN_H, "CLOSE ALL",   C'80,40,80',  clrWhite, 8);
   y += BTN_H + MARGIN;
   CreateButton(PANEL_PREFIX + "CLOSE_PROFIT", px+MARGIN,          y, halfW, BTN_H, "CLOSE PROFIT", C'20,80,20',  clrWhite, 9);
   CreateButton(PANEL_PREFIX + "CLOSE_LOSS",   px+MARGIN*2+halfW,  y, halfW, BTN_H, "CLOSE LOSS",   C'80,20,20',  clrWhite, 9);
   y += BTN_H + MARGIN;
   CreateLabel(PANEL_PREFIX + "PNL_BUY",  px+MARGIN,        y, "Buy: ---",  clrSilver, 8, "Arial");
   CreateLabel(PANEL_PREFIX + "PNL_SELL", px+MARGIN+halfW,  y, "Sell: ---", clrSilver, 8, "Arial");
   y += 14 + MARGIN;
   CreateLabel(PANEL_PREFIX + "DAILY_PNL", px+MARGIN, y, "Day P&L (closed): ---", clrSilver, 8, "Arial");
   y += 14 + MARGIN;

   //--- BREAK EVEN
   CreateLabel(PANEL_PREFIX + "SEC4", px+MARGIN, y, "──── BREAK EVEN ──────────────────", C'80,80,100', 7, "Arial");
   y += 14;

   int beEditW = 52, beB1W = 44, beB2W = 50;
   int beEditX = px + MARGIN + 50;
   CreateLabel(PANEL_PREFIX + "BE_OFF_LBL", px+MARGIN,              y+5, "Offset", clrSilver, 8, "Arial");
   CreateEdit(PANEL_PREFIX + "EDIT_BE",     beEditX,                y+1, beEditW, BTN_SM_H-2,
              IntegerToString(g_be_offset), C'15,15,25', clrWhite, C'60,60,90', 9);
   CreateLabel(PANEL_PREFIX + "BE_PT_LBL",  beEditX+beEditW+2,      y+5, "pt", clrSilver, 8, "Arial");
   CreateButton(PANEL_PREFIX + "BE_EQ_SL",  beEditX+beEditW+18,     y, beB1W, BTN_SM_H, "= SL",  C'80,20,20', clrWhite, 8);
   CreateButton(PANEL_PREFIX + "BE_EQ_TP1", beEditX+beEditW+18+beB1W+2, y, beB2W, BTN_SM_H, "= TP1", C'15,70,15', clrWhite, 8);
   y += BTN_SM_H + MARGIN;

   CreateButton(PANEL_PREFIX + "BE_BUY",  px+MARGIN,          y, halfW, BTN_H, "BE BUY",  InpBuyColor,  clrWhite, 9);
   CreateButton(PANEL_PREFIX + "BE_SELL", px+MARGIN*2+halfW,  y, halfW, BTN_H, "BE SELL", InpSellColor, clrWhite, 9);
}

//+------------------------------------------------------------------+
//| Full panel update (called from button clicks / edit commits)     |
//+------------------------------------------------------------------+
void UpdatePanel()
{
   if(!g_panelInit) return;

   double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double pt   = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    digs = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   int    pw   = PANEL_W;

   //--- Sync edit fields
   ObjectSetString(0, PANEL_PREFIX+"EDIT_LOTS",    OBJPROP_TEXT, DoubleToString(g_lots, 2));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_LOTSTEP", OBJPROP_TEXT, DoubleToString(g_lotStep, 2));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_RISKPCT", OBJPROP_TEXT, DoubleToString(g_riskPct, 2));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_RISKUSD", OBJPROP_TEXT, DoubleToString(g_riskUSD, 2));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_SL",      OBJPROP_TEXT, IntegerToString(g_sl_pts));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_TP1",     OBJPROP_TEXT, IntegerToString(g_tp1_pts));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_RR",      OBJPROP_TEXT, DoubleToString(g_rr, 2));
   ObjectSetString(0, PANEL_PREFIX+"EDIT_BE",      OBJPROP_TEXT, IntegerToString(g_be_offset));

   //--- Mode button highlights
   ObjectSetInteger(0, PANEL_PREFIX+"MODE_FIXED",   OBJPROP_BGCOLOR, g_lotMode==0 ? C'20,80,180' : C'30,50,80');
   ObjectSetInteger(0, PANEL_PREFIX+"MODE_RISKPCT", OBJPROP_BGCOLOR, g_lotMode==1 ? C'20,120,20' : C'30,50,30');
   ObjectSetInteger(0, PANEL_PREFIX+"MODE_RISKUSD", OBJPROP_BGCOLOR, g_lotMode==2 ? C'20,120,20' : C'30,50,30');

   //--- Show/hide risk edits (push off-screen when inactive)
   // rxStart mirrors CreatePanelBody: stepLblX + 28 + eStepW + 4
   // stepLblX = px+MARGIN+aW*2+eLotsW+10 = 6+30*2+58+10 = 134
   // rxStart  = 134+28+48+4 = 214 (absolute X)
   int rxStart = InpPanelX + 214;
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_RISKPCT",  OBJPROP_XDISTANCE, g_lotMode==1 ? rxStart : -400);
   ObjectSetInteger(0, PANEL_PREFIX+"RISKPCT_LBL",   OBJPROP_XDISTANCE, g_lotMode==1 ? rxStart+58+2 : -400);
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_RISKUSD",  OBJPROP_XDISTANCE, g_lotMode==2 ? rxStart : -400);
   ObjectSetInteger(0, PANEL_PREFIX+"RISKUSD_LBL",   OBJPROP_XDISTANCE, g_lotMode==2 ? rxStart+58+2 : -400);

   //--- SL/TP toggle button states
   ObjectSetString(0,  PANEL_PREFIX+"SL_TOGGLE",  OBJPROP_TEXT,    g_sl_active  ? "ON" : "OFF");
   ObjectSetInteger(0, PANEL_PREFIX+"SL_TOGGLE",  OBJPROP_BGCOLOR, g_sl_active  ? C'15,110,15' : C'100,15,15');
   ObjectSetString(0,  PANEL_PREFIX+"TP1_TOGGLE", OBJPROP_TEXT,    g_tp1_active ? "ON" : "OFF");
   ObjectSetInteger(0, PANEL_PREFIX+"TP1_TOGGLE", OBJPROP_BGCOLOR, g_tp1_active ? C'15,110,15' : C'100,15,15');
   ObjectSetString(0,  PANEL_PREFIX+"RR_TOGGLE",  OBJPROP_TEXT,    g_useRR ? "ON" : "OFF");
   ObjectSetInteger(0, PANEL_PREFIX+"RR_TOGGLE",  OBJPROP_BGCOLOR, g_useRR ? C'15,110,15' : C'100,15,15');

   //--- Dim edit text when row inactive
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_SL",  OBJPROP_COLOR, g_sl_active  ? clrOrangeRed : clrDimGray);
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_TP1", OBJPROP_COLOR, g_tp1_active ? (g_useRR ? clrDimGray : clrLime) : clrDimGray);
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_TP1", OBJPROP_READONLY, g_useRR);
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_RR",  OBJPROP_COLOR, g_useRR ? clrAqua : clrDimGray);

   //--- SL/TP price labels
   if(ask > 0 && pt > 0)
   {
      if(g_sl_active && g_sl_pts > 0)
         ObjectSetString(0, PANEL_PREFIX+"SL_PRICE", OBJPROP_TEXT,
            DoubleToString(ask-g_sl_pts*pt,digs) + "/" + DoubleToString(bid+g_sl_pts*pt,digs));
      else
         ObjectSetString(0, PANEL_PREFIX+"SL_PRICE", OBJPROP_TEXT, "---");

      if(g_tp1_active && g_tp1_pts > 0)
         ObjectSetString(0, PANEL_PREFIX+"TP1_PRICE", OBJPROP_TEXT,
            DoubleToString(ask+g_tp1_pts*pt,digs) + "/" + DoubleToString(bid-g_tp1_pts*pt,digs));
      else
         ObjectSetString(0, PANEL_PREFIX+"TP1_PRICE", OBJPROP_TEXT, "---");
   }

   //--- Risk/Reward summary
   double rUSD = g_sl_active  ? CalcUSD(g_lots, g_sl_pts)         : 0;
   double t1   = g_tp1_active ? CalcUSD(g_lots, g_tp1_pts, false) : 0;
   double rr1  = (rUSD > 0 && t1 > 0) ? t1/rUSD : 0;
   double margin = CalcMarginUSD(g_lots);
   string rrStr = "Risk -$" + DoubleToString(rUSD, 2);
   if(g_tp1_active && g_tp1_pts > 0) rrStr += "  TP1 +$" + DoubleToString(t1,2) + " (" + DoubleToString(rr1,2) + "R)";
   if(g_useRR) rrStr += "  [RR " + DoubleToString(g_rr,2) + "]";
   if(margin > 0) rrStr += "  Mgn $" + DoubleToString(margin,2);
   ObjectSetString(0,  PANEL_PREFIX+"RR_DISPLAY", OBJPROP_TEXT,  rrStr);
   ObjectSetInteger(0, PANEL_PREFIX+"RR_DISPLAY", OBJPROP_COLOR, rUSD > 0 ? clrAqua : clrSilver);

   //--- Preview toggle buttons
   // BUY preview button: dim when buy positions open (auto-hidden)
   bool pbDimmed = g_hasOpenBuy;
   ObjectSetString(0,  PANEL_PREFIX+"PREVIEW_BUY",  OBJPROP_TEXT,
      g_showPreviewBuy ? "PREVIEW BUY  [ON]" : "PREVIEW BUY  [OFF]");
   ObjectSetInteger(0, PANEL_PREFIX+"PREVIEW_BUY",  OBJPROP_BGCOLOR,
      pbDimmed ? C'15,30,50' : (g_showPreviewBuy ? C'20,70,130' : C'40,40,60'));

   bool psDimmed = g_hasOpenSell;
   ObjectSetString(0,  PANEL_PREFIX+"PREVIEW_SELL", OBJPROP_TEXT,
      g_showPreviewSell ? "PREVIEW SELL  [ON]" : "PREVIEW SELL  [OFF]");
   ObjectSetInteger(0, PANEL_PREFIX+"PREVIEW_SELL", OBJPROP_BGCOLOR,
      psDimmed ? C'50,15,15' : (g_showPreviewSell ? C'110,20,20' : C'40,40,60'));

   //--- Ask/Bid labels
   if(ask > 0)
   {
      ObjectSetString(0, PANEL_PREFIX+"BUY_PRICE",  OBJPROP_TEXT, "ASK " + DoubleToString(ask,digs) + "  " + DoubleToString(g_lots,2) + "L");
      ObjectSetString(0, PANEL_PREFIX+"SELL_PRICE", OBJPROP_TEXT, DoubleToString(g_lots,2) + "L  BID " + DoubleToString(bid,digs));
   }

   ChartRedraw();
}

//+------------------------------------------------------------------+
//| Live price labels only (tick/timer, avoids resetting edit fields)|
//+------------------------------------------------------------------+
void UpdateLiveLabels()
{
   if(!g_panelInit) return;
   double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   int    digs = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   if(ask <= 0) return;
   ObjectSetString(0, PANEL_PREFIX+"BUY_PRICE",  OBJPROP_TEXT, "ASK " + DoubleToString(ask,digs) + "  " + DoubleToString(g_lots,2) + "L");
   ObjectSetString(0, PANEL_PREFIX+"SELL_PRICE", OBJPROP_TEXT, DoubleToString(g_lots,2) + "L  BID " + DoubleToString(bid,digs));
}

//+------------------------------------------------------------------+
//| P&L labels only (tick/timer)                                     |
//+------------------------------------------------------------------+
void UpdatePnLLabels()
{
   if(!g_panelInit) return;
   double bPnL = 0, sPnL = 0;
   int    bCnt = 0, sCnt = 0;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol)
      {
         double p = posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
         if(posInfo.PositionType() == POSITION_TYPE_BUY)  { bPnL += p; bCnt++; }
         if(posInfo.PositionType() == POSITION_TYPE_SELL) { sPnL += p; sCnt++; }
      }
   }
   string bs = "Buy(" + IntegerToString(bCnt) + "): " + (bPnL >= 0 ? "+" : "") + DoubleToString(bPnL, 2);
   string ss = "Sell(" + IntegerToString(sCnt) + "): " + (sPnL >= 0 ? "+" : "") + DoubleToString(sPnL, 2);
   ObjectSetString(0,  PANEL_PREFIX+"PNL_BUY",  OBJPROP_TEXT,  bs);
   ObjectSetString(0,  PANEL_PREFIX+"PNL_SELL", OBJPROP_TEXT,  ss);
   ObjectSetInteger(0, PANEL_PREFIX+"PNL_BUY",  OBJPROP_COLOR, bPnL >= 0 ? clrLime : clrOrangeRed);
   ObjectSetInteger(0, PANEL_PREFIX+"PNL_SELL", OBJPROP_COLOR, sPnL >= 0 ? clrLime : clrOrangeRed);
   UpdateDailyPnLLabel();
   ChartRedraw();
}
//+------------------------------------------------------------------+
