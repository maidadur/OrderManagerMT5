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
input int      InpSLTPStep      = 250;     // SL/TP step (points)
input double   InpDefaultRR     = 1.0;    // Default RR (TP1 = SL * RR)
input double   InpRRStep        = 0.25;   // RR step

input group "=== Auto Break Even Settings ==="
input bool     InpAutoBE_Enabled    = false; // Enable auto SL to breakeven
input double   InpAutoBE_TriggerPct = 90.0;  // Trigger: % of price path to TP
input double   InpAutoBE_OffsetPct  = 10.0;  // Offset: % of TP distance locked as profit (from entry)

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
input double   InpMaxDailyLoss  = 500.0;  // Max daily loss (USD, 0=disabled)
input int      InpMaxTradesPerDay = 10;    // Max trades per day (0=disabled)
input int      InpMaxLossesPerDay = 0;     // Max losing trades per day (0=disabled)
input int      InpManualCloseDelaySec = 5; // Close manual trades after N sec when blocked
input bool     InpCloseOnFloatingLoss = false; // Close all positions if closed+floating P&L exceeds max loss
input int      InpCooldownMinutes = 10;    // Lock trading N min after a position closes on this symbol (0=disabled). Does NOT flag status file as PROHIBITED.

input group "=== Keybinding Settings ==="
input bool     InpEnableKeybindings = true; // Enable CTRL+SHIFT+Arrow hotkeys (SL +/-, Buy/Sell). Requires "Allow DLL imports".

//--- Win32 key state (needed: OnChartEvent doesn't report Ctrl/Shift modifiers)
#define VK_SHIFT   0x10
#define VK_CONTROL 0x11
#define VK_LEFT    0x25
#define VK_UP      0x26
#define VK_RIGHT   0x27
#define VK_DOWN    0x28
#define VK_HOME    0x24
#define VK_END     0x23
#define VK_NEXT    0x22  // Page Down
#import "user32.dll"
   int GetAsyncKeyState(int vKey);
#import

//--- Object name prefixes
#define PANEL_PREFIX   "OMP_"
#define LINE_PFX       "OML_"
#define INFO_NAME      "OMI_SIZE_INFO"
#define FLOAT_PREFIX   "OMF_"       // floating drag-to-limit button
#define DRAG_PREFIX    "OML_DRAG_"  // lines shown while dragging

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
#define GV_MINLOTS     "_OM_minl_"
#define GV_MAXLOTS     "_OM_maxl_"
#define GV_SLTPSTEP    "_OM_stst_"
#define GV_RRSTEP      "_OM_rrst_"
#define GV_COMMISSION  "_OM_comm_"
#define GV_MAXWIN      "_OM_mxw_"
#define GV_MAXLOSS     "_OM_mxl_"
#define GV_MAXTRADES   "_OM_mxt_"
#define GV_MAXLOSSES   "_OM_mxls_"
#define GV_CLOSEDELAY  "_OM_ccd_"
#define GV_CLOSEFLOAT  "_OM_ccf_"
#define GV_PANELX      "_OM_px_"
#define GV_PANELY      "_OM_py_"
#define GV_COOLDOWNMIN   "_OM_cdm_"
#define GV_COOLDOWNUNTIL "_OM_cdu_"
#define GV_COOLDOWNDEAL  "_OM_cdd_"
#define GV_AUTOBE_EN     "_OM_abe_"
#define GV_AUTOBE_TRIG   "_OM_abt_"
#define GV_AUTOBE_OFF    "_OM_abo_"
#define GV_FLOATX        "_OM_fx_"
#define GV_FLOATY        "_OM_fy_"

//--- EA constants
#define EA_MAGIC       202600

//--- Panel dimensions
#define PANEL_W        390
#define PANEL_H        580
#define SETTINGS_H     632
#define BTN_H          30
#define BTN_SM_H       24
#define MARGIN         6
#define EDIT_H         22
#define FLOAT_GRIP_W   20
#define FLOAT_BTN_W    110
#define FLOAT_H        30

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
bool   g_tp1_locked     = false;
bool   g_minimized      = false;
bool   g_settingsOpen   = false;
int    g_be_offset      = 0;
bool   g_autoBE_enabled    = false;
double g_autoBE_triggerPct = 90.0;
double g_autoBE_offsetPct  = 10.0;
double g_minLots           = 0;
double g_maxLots           = 0;
int    g_slTpStep          = 0;
double g_rrStep            = 0;
double g_commissionPerLot  = 0;
double g_maxDailyWin       = 0;
double g_maxDailyLoss      = 0;
int    g_maxTradesPerDay   = 0;
int    g_maxLossesPerDay   = 0;
int    g_manualCloseDelaySec = 0;
bool   g_closeOnFloatingLoss = false;
int    g_panelX            = 0;
int    g_panelY            = 0;
color  g_buyColor          = clrDodgerBlue;
color  g_sellColor         = clrCrimson;
color  g_panelBg           = C'30,30,40';
int    g_cooldownMinutes   = 0;
datetime g_cooldownUntil   = 0;
ulong  g_lastCloseDealTicket = 0;
bool   g_hasOpenBuy     = false;   // any open buy position on this symbol
bool   g_hasOpenSell    = false;   // any open sell position on this symbol
ulong  g_lockTickets[];            // tickets whose TP is frozen by TP1_LOCK
double g_lockTPs[];                // TP price to enforce for each locked ticket
double g_dailyPnL       = 0;       // today's realised + floating P&L
int    g_dailyTradeCount = 0;      // today's opened trade count (whole account)
int    g_dailyLossCount  = 0;      // today's closed LOSING trade count (whole account)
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

//--- Drag-to-limit state
#define DRAG_NONE   0
#define DRAG_ORDER  1   // dragging an order onto the chart
#define DRAG_BUTTON 2   // moving the floating button itself
int    g_dragMode      = DRAG_NONE;
int    g_floatX        = 0;
int    g_floatY        = 0;
int    g_grabDX        = 0;
int    g_grabDY        = 0;
bool   g_mouseWasDown  = false;
bool   g_scrollDefault = true;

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
   if(!g_tradingBlocked && !IsCooldownActive())
   {
      ClearManualTicketTracking();
      return;
   }

   CancelPendingOrdersOnSymbol();

   datetime now = TimeCurrent();
   int grace = MathMax(0, g_manualCloseDelaySec);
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
//| Post-close cooldown: locks trading for N minutes after any       |
//| position on this symbol closes, WITHOUT flagging the status file |
//| as PROHIBITED (the terminal-guard task must not fire for this).  |
//+------------------------------------------------------------------+
bool IsCooldownActive()
{
   return g_cooldownMinutes > 0 && TimeCurrent() < g_cooldownUntil;
}

// On startup, find the latest already-closed deal on this symbol today so a
// restart doesn't re-trigger a fresh cooldown for an old close.
void InitCooldownBaseline()
{
   datetime dayStart = StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   if(!HistorySelect(dayStart, TimeCurrent())) return;
   for(int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != _Symbol) continue;
      ENUM_DEAL_TYPE dtype = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket, DEAL_TYPE);
      if(dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL) continue;
      ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) continue;
      if(ticket > g_lastCloseDealTicket) g_lastCloseDealTicket = ticket;
   }
}

// Scans today's deals on this symbol for closes newer than the last one seen;
// any such close (re)starts the cooldown window.
void CheckCooldownTrigger()
{
   if(g_cooldownMinutes <= 0) return;
   datetime dayStart = StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   if(!HistorySelect(dayStart, TimeCurrent())) return;
   ulong maxTicket = g_lastCloseDealTicket;
   bool found = false;
   for(int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket <= g_lastCloseDealTicket) continue;
      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != _Symbol) continue;
      ENUM_DEAL_TYPE dtype = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket, DEAL_TYPE);
      if(dtype != DEAL_TYPE_BUY && dtype != DEAL_TYPE_SELL) continue;
      ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) continue;
      found = true;
      if(ticket > maxTicket) maxTicket = ticket;
   }
   if(found)
   {
      g_cooldownUntil = TimeCurrent() + g_cooldownMinutes * 60;
      g_lastCloseDealTicket = maxTicket;
      SaveGlobals();
   }
}

void HideCooldownOverlay()
{
   DeleteObj(PANEL_PREFIX+"COOL_BG");
   DeleteObj(PANEL_PREFIX+"COOL_LBL1");
   DeleteObj(PANEL_PREFIX+"COOL_LBL2");
}

void ShowCooldownOverlay()
{
   int px = 0, py = 0;
   int pw = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
   int ph = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
   int cx = px + pw / 2;
   int cy = py + ph / 2;
   CreateRect(PANEL_PREFIX+"COOL_BG", px, py, pw, ph, C'90,65,0', C'170,120,0');

   int remain = (int)(g_cooldownUntil - TimeCurrent());
   if(remain < 0) remain = 0;
   string remainStr = IntegerToString(remain/60) + "m " + IntegerToString(remain%60) + "s";

   CreateCenteredLabel(PANEL_PREFIX+"COOL_LBL1", cx, cy - 12, "COOLDOWN AFTER CLOSE", clrWhite, 11);
   CreateCenteredLabel(PANEL_PREFIX+"COOL_LBL2", cx, cy + 10, "Trading resumes in " + remainStr, clrYellow, 9);
   ChartRedraw();
}

//| Shows/hides the cooldown overlay; the daily-limit overlay (more  |
//| severe) takes precedence when both are active.                  |
void CheckCooldownOverlay()
{
   if(g_tradingBlocked) { HideCooldownOverlay(); return; }
   if(IsCooldownActive() && !HasOpenEAPositions()) ShowCooldownOverlay();
   else HideCooldownOverlay();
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
   GlobalVariableSet(GV_MINLOTS     + s, g_minLots);
   GlobalVariableSet(GV_MAXLOTS     + s, g_maxLots);
   GlobalVariableSet(GV_SLTPSTEP    + s, g_slTpStep);
   GlobalVariableSet(GV_RRSTEP      + s, g_rrStep);
   GlobalVariableSet(GV_COMMISSION  + s, g_commissionPerLot);
   GlobalVariableSet(GV_MAXWIN      + s, g_maxDailyWin);
   GlobalVariableSet(GV_MAXLOSS     + s, g_maxDailyLoss);
   GlobalVariableSet(GV_MAXTRADES   + s, g_maxTradesPerDay);
   GlobalVariableSet(GV_MAXLOSSES   + s, g_maxLossesPerDay);
   GlobalVariableSet(GV_CLOSEDELAY  + s, g_manualCloseDelaySec);
   GlobalVariableSet(GV_CLOSEFLOAT  + s, g_closeOnFloatingLoss ? 1 : 0);
   GlobalVariableSet(GV_PANELX      + s, g_panelX);
   GlobalVariableSet(GV_PANELY      + s, g_panelY);
   GlobalVariableSet(GV_COOLDOWNMIN   + s, g_cooldownMinutes);
   GlobalVariableSet(GV_COOLDOWNUNTIL + s, (double)g_cooldownUntil);
   GlobalVariableSet(GV_COOLDOWNDEAL  + s, (double)g_lastCloseDealTicket);
   GlobalVariableSet(GV_AUTOBE_EN   + s, g_autoBE_enabled ? 1 : 0);
   GlobalVariableSet(GV_AUTOBE_TRIG + s, g_autoBE_triggerPct);
   GlobalVariableSet(GV_AUTOBE_OFF  + s, g_autoBE_offsetPct);
   GlobalVariableSet(GV_FLOATX + s, g_floatX);
   GlobalVariableSet(GV_FLOATY + s, g_floatY);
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
   if(GlobalVariableCheck(GV_MINLOTS    + s)) g_minLots           = GlobalVariableGet(GV_MINLOTS    + s);
   if(GlobalVariableCheck(GV_MAXLOTS    + s)) g_maxLots           = GlobalVariableGet(GV_MAXLOTS    + s);
   if(GlobalVariableCheck(GV_SLTPSTEP   + s)) g_slTpStep          = (int)GlobalVariableGet(GV_SLTPSTEP   + s);
   if(GlobalVariableCheck(GV_RRSTEP     + s)) g_rrStep            = GlobalVariableGet(GV_RRSTEP     + s);
   if(GlobalVariableCheck(GV_COMMISSION + s)) g_commissionPerLot  = GlobalVariableGet(GV_COMMISSION + s);
   if(GlobalVariableCheck(GV_MAXWIN     + s)) g_maxDailyWin       = GlobalVariableGet(GV_MAXWIN     + s);
   if(GlobalVariableCheck(GV_MAXLOSS    + s)) g_maxDailyLoss      = GlobalVariableGet(GV_MAXLOSS    + s);
   if(GlobalVariableCheck(GV_MAXTRADES  + s)) g_maxTradesPerDay   = (int)GlobalVariableGet(GV_MAXTRADES  + s);
   if(GlobalVariableCheck(GV_MAXLOSSES  + s)) g_maxLossesPerDay   = (int)GlobalVariableGet(GV_MAXLOSSES  + s);
   if(GlobalVariableCheck(GV_CLOSEDELAY + s)) g_manualCloseDelaySec = (int)GlobalVariableGet(GV_CLOSEDELAY + s);
   if(GlobalVariableCheck(GV_CLOSEFLOAT + s)) g_closeOnFloatingLoss = GlobalVariableGet(GV_CLOSEFLOAT + s) != 0;
   if(GlobalVariableCheck(GV_PANELX     + s)) g_panelX            = (int)GlobalVariableGet(GV_PANELX     + s);
   if(GlobalVariableCheck(GV_PANELY     + s)) g_panelY            = (int)GlobalVariableGet(GV_PANELY     + s);
   if(GlobalVariableCheck(GV_COOLDOWNMIN   + s)) g_cooldownMinutes = (int)GlobalVariableGet(GV_COOLDOWNMIN   + s);
   if(GlobalVariableCheck(GV_COOLDOWNUNTIL + s)) g_cooldownUntil   = (datetime)GlobalVariableGet(GV_COOLDOWNUNTIL + s);
   if(GlobalVariableCheck(GV_COOLDOWNDEAL  + s)) g_lastCloseDealTicket = (ulong)GlobalVariableGet(GV_COOLDOWNDEAL  + s);
   if(GlobalVariableCheck(GV_AUTOBE_EN   + s)) g_autoBE_enabled    = GlobalVariableGet(GV_AUTOBE_EN   + s) != 0;
   if(GlobalVariableCheck(GV_AUTOBE_TRIG + s)) g_autoBE_triggerPct = GlobalVariableGet(GV_AUTOBE_TRIG + s);
   if(GlobalVariableCheck(GV_AUTOBE_OFF  + s)) g_autoBE_offsetPct  = GlobalVariableGet(GV_AUTOBE_OFF  + s);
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
   g_minLots           = InpMinLots;
   g_maxLots           = InpMaxLots;
   g_slTpStep          = InpSLTPStep;
   g_rrStep             = InpRRStep;
   g_commissionPerLot   = InpCommissionPerLot;
   g_maxDailyWin        = InpMaxDailyWin;
   g_maxDailyLoss       = InpMaxDailyLoss;
   g_maxTradesPerDay    = InpMaxTradesPerDay;
   g_maxLossesPerDay    = InpMaxLossesPerDay;
   g_manualCloseDelaySec = InpManualCloseDelaySec;
   g_closeOnFloatingLoss = InpCloseOnFloatingLoss;
   g_panelX             = InpPanelX;
   g_panelY             = InpPanelY;
   g_buyColor           = InpBuyColor;
   g_sellColor          = InpSellColor;
   g_panelBg            = InpPanelBg;
   g_cooldownMinutes    = InpCooldownMinutes;
   g_autoBE_enabled     = InpAutoBE_Enabled;
   g_autoBE_triggerPct  = InpAutoBE_TriggerPct;
   g_autoBE_offsetPct   = InpAutoBE_OffsetPct;

   g_floatX = g_panelX + PANEL_W + 10;
   g_floatY = g_panelY;

   RestoreGlobals();   // overrides defaults if saved values exist
   if(GlobalVariableCheck(GV_FLOATX + _Symbol)) g_floatX = (int)GlobalVariableGet(GV_FLOATX + _Symbol);
   if(GlobalVariableCheck(GV_FLOATY + _Symbol)) g_floatY = (int)GlobalVariableGet(GV_FLOATY + _Symbol);
   g_lastBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   InitCooldownBaseline();

   trade.SetExpertMagicNumber(EA_MAGIC);
   trade.SetDeviationInPoints(10);

   CheckOpenPositions();
   CreatePanel();
   UpdatePanel();
   UpdatePreviewLines();
   CreateFloatButton();
   g_scrollDefault = (bool)ChartGetInteger(0, CHART_MOUSE_SCROLL);
   ChartSetInteger(0, CHART_EVENT_MOUSE_MOVE, true);
   CheckRiskLimits();
   WriteStatusFlag(g_tradingBlocked);

   EventSetTimer(1);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   ChartSetInteger(0, CHART_MOUSE_SCROLL, g_scrollDefault);
   SaveGlobals();
   DeleteAllObjects();
   ChartRedraw();
}

void OnTimer()
{
   CheckOpenPositions();
   CheckCooldownTrigger();
   CheckRiskLimits();
   WriteStatusFlag(g_tradingBlocked);
   EnforceBlockedTrading();
   CheckAutoBreakEven();
   EnforceTPLock();
   CheckCooldownOverlay();
   UpdateSizeInfo();
   if(g_panelInit) { UpdatePnLLabels(); UpdateLiveLabels(); }
   if(g_showPreviewBuy || g_showPreviewSell) UpdatePreviewLines();
}

void OnTick()
{
   bool prevBuy  = g_hasOpenBuy;
   bool prevSell = g_hasOpenSell;
   CheckOpenPositions();
   CheckCooldownTrigger();
   CheckRiskLimits();
      EnforceBlockedTrading();
   CheckAutoBreakEven();
   EnforceTPLock();
   CheckCooldownOverlay();
   // Refresh preview lines when position state changes or preview is active
   bool stateChanged = (prevBuy != g_hasOpenBuy || prevSell != g_hasOpenSell);
   if(stateChanged || g_showPreviewBuy || g_showPreviewSell) UpdatePreviewLines();
   if(g_panelInit) { UpdatePnLLabels(); UpdateLiveLabels(); }
}

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
{
   if(id == CHARTEVENT_OBJECT_CLICK)   { HandleButtonClick(sparam); ChartRedraw(); }
   if(id == CHARTEVENT_OBJECT_ENDEDIT) { HandleEditEnd(sparam);     ChartRedraw(); }
   if(id == CHARTEVENT_KEYDOWN)        { HandleKeyDown((int)lparam); ChartRedraw(); }
   if(id == CHARTEVENT_MOUSE_MOVE)     HandleMouseMove((int)lparam, (int)dparam, (int)StringToInteger(sparam));
}

//+------------------------------------------------------------------+
//| CTRL+SHIFT+Arrow hotkeys: SL +/- step, one-click Buy/Sell         |
//+------------------------------------------------------------------+
bool IsKeyDown(int vKey) { return (GetAsyncKeyState(vKey) & 0x8000) != 0; }

void CloseAll(); // forward declaration (defined below)
void SetBreakEven(ENUM_POSITION_TYPE type); // forward declaration (defined below)
void ExecuteBuy(); // forward declaration (defined below)
void ExecuteSell(); // forward declaration (defined below)
void RecalcLotsFromRisk(); // forward declaration (defined below)
void RecalcTPFromRR(); // forward declaration (defined below)
void UpdatePanel(); // forward declaration (defined below)
void UpdatePreviewLines(); // forward declaration (defined below)

void HandleKeyDown(int vkey)
{
   if(vkey == 27 && g_dragMode == DRAG_ORDER) { EndDrag(); return; } // Esc cancels drag

   if(!InpEnableKeybindings) return;
   if(!IsKeyDown(VK_CONTROL) || !IsKeyDown(VK_SHIFT)) return;

   switch(vkey)
   {
      case VK_UP:
         g_sl_pts += g_slTpStep;
         RecalcLotsFromRisk(); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines();
         break;
      case VK_DOWN:
         g_sl_pts = MathMax(g_slTpStep, g_sl_pts - g_slTpStep);
         RecalcLotsFromRisk(); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines();
         break;
      case VK_LEFT:
         ExecuteBuy();
         break;
      case VK_RIGHT:
         ExecuteSell();
         break;
      case VK_END:
         CloseAll();
         UpdatePnLLabels();
         break;
      case VK_NEXT:
         SetBreakEven(POSITION_TYPE_BUY);
         SetBreakEven(POSITION_TYPE_SELL);
         break;
   }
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
//| Count today's CLOSED LOSING trades (whole account, same scope as |
//| CalcDailyTradeCount). A trade counts as a loss when its net      |
//| result (profit+swap+commission, summed over all deals sharing    |
//| its position id) is negative.                                    |
//+------------------------------------------------------------------+
int CalcDailyLossCount()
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
         long posId = (long)HistoryDealGetInteger(ticket, DEAL_POSITION_ID);
         double net = HistoryDealGetDouble(ticket, DEAL_PROFIT)
                    + HistoryDealGetDouble(ticket, DEAL_SWAP)
                    + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
         // fold in the entry (IN) deal's commission, some brokers book it there
         for(int j = 0; j < HistoryDealsTotal(); j++)
         {
            ulong t2 = HistoryDealGetTicket(j);
            if(t2 == ticket) continue;
            if((long)HistoryDealGetInteger(t2, DEAL_POSITION_ID) != posId) continue;
            ENUM_DEAL_ENTRY e2 = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(t2, DEAL_ENTRY);
            if(e2 != DEAL_ENTRY_IN) continue;
            net += HistoryDealGetDouble(t2, DEAL_COMMISSION);
         }
         if(net < 0) count++;
      }
   }
   return count;
}

//+------------------------------------------------------------------+
//| Floating P&L of all currently open positions (account-wide,      |
//| same scope as CalcDailyPnL/CalcDailyTradeCount)                  |
//+------------------------------------------------------------------+
double CalcFloatingPnL()
{
   double pnl = 0;
   for(int i = 0; i < PositionsTotal(); i++)
      if(posInfo.SelectByIndex(i))
         pnl += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
   return pnl;
}

void CloseAll(); // forward declaration (defined below; needed by CheckRiskLimits)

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
   return (g_maxDailyWin  > 0 && g_dailyPnL >=  g_maxDailyWin)
       || (g_maxDailyLoss > 0 && g_dailyPnL <= -g_maxDailyLoss)
       || (g_maxTradesPerDay > 0 && g_dailyTradeCount >= g_maxTradesPerDay)
       || (g_maxLossesPerDay > 0 && g_dailyLossCount >= g_maxLossesPerDay);
}

//+------------------------------------------------------------------+
//| Write block status to this terminal's own data-folder Files dir  |
//| for an external watchdog. Deliberately NOT Common\Files: that    |
//| folder is shared by every MT5 install on the Windows account, so |
//| a block on one terminal/account would flag (and get the guard to |
//| kill) every other terminal too. The local Files folder still     |
//| survives EA removal/disable and terminal close, but stays scoped |
//| to this one terminal instance.                                   |
//+------------------------------------------------------------------+
// Account number in the filename: the same terminal data folder can be
// re-used across logins (log out of one account, into another), and a
// stale flag left over from a previous account must never block a
// different one now sharing that folder.
string StatusFlagFile()
{
   return "OrdersManager_status_" + IntegerToString((int)AccountInfoInteger(ACCOUNT_LOGIN)) + ".txt";
}

void WriteStatusFlag(bool blocked)
{
   int h = FileOpen(StatusFlagFile(), FILE_WRITE|FILE_TXT|FILE_ANSI);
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
   if(g_maxDailyWin  > 0 && g_dailyPnL >=  g_maxDailyWin)
      reason = "total win +" + DoubleToString(g_dailyPnL, 2) + "$ / limit $" + DoubleToString(g_maxDailyWin, 2);
   if(g_maxDailyLoss > 0 && g_dailyPnL <= -g_maxDailyLoss)
      reason = "total loss " + DoubleToString(g_dailyPnL, 2) + "$ / limit -$" + DoubleToString(g_maxDailyLoss, 2);
   if(g_maxTradesPerDay > 0 && g_dailyTradeCount >= g_maxTradesPerDay)
      reason = "trades today " + IntegerToString(g_dailyTradeCount) + " / limit " + IntegerToString(g_maxTradesPerDay);
   if(g_maxLossesPerDay > 0 && g_dailyLossCount >= g_maxLossesPerDay)
      reason = "losses today " + IntegerToString(g_dailyLossCount) + " / limit " + IntegerToString(g_maxLossesPerDay);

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
   if(!g_panelInit || g_settingsOpen) return;
   string pnlStr = (g_dailyPnL >= 0 ? "+" : "") + DoubleToString(g_dailyPnL, 2) + "$";
   string txt = "Day P&L (closed): " + pnlStr;
   if(g_maxDailyWin  > 0) txt += "   Win lim: $"  + DoubleToString(g_maxDailyWin,  0);
   if(g_maxDailyLoss > 0) txt += "  Loss lim: -$" + DoubleToString(g_maxDailyLoss, 0);
   if(g_maxTradesPerDay > 0) txt += "  Trades: " + IntegerToString(g_dailyTradeCount) + "/" + IntegerToString(g_maxTradesPerDay);
   if(g_maxLossesPerDay > 0) txt += "  Losses: " + IntegerToString(g_dailyLossCount) + "/" + IntegerToString(g_maxLossesPerDay);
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
      g_dailyLossCount = CalcDailyLossCount();
      if(g_panelInit) { UpdateDailyPnLLabel(); UpdatePanel(); }
      ChartRedraw();
      return;
   }

   g_dailyPnL = CalcDailyPnL();
   g_dailyTradeCount = CalcDailyTradeCount();
   g_dailyLossCount = CalcDailyLossCount();

   if(g_closeOnFloatingLoss && g_maxDailyLoss > 0)
   {
      double combinedPnL = g_dailyPnL + CalcFloatingPnL();
      if(combinedPnL <= -g_maxDailyLoss) CloseAll();
   }

   if(g_tradingBlocked)
   {
      if(balanceChanged &&!IsDailyLimitBreached())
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
      if(d > 0) g_lots = NormalizeDouble(MathMax(g_minLots, MathMin(g_maxLots, d)), 2);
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
      if(v >= 0 && !g_useRR && !g_tp1_locked) g_tp1_pts = v;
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
   else if(name == PANEL_PREFIX + "SET_MINLOTS")
   {
      double d = StringToDouble(val);
      if(d > 0) g_minLots = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_MAXLOTS")
   {
      double d = StringToDouble(val);
      if(d > 0) g_maxLots = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_LOTSTEP")
   {
      double d = StringToDouble(val);
      if(d > 0) g_lotStep = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_SLTPSTEP")
   {
      int v = (int)StringToInteger(val);
      if(v > 0) g_slTpStep = v;
   }
   else if(name == PANEL_PREFIX + "SET_RRSTEP")
   {
      double d = StringToDouble(val);
      if(d > 0) g_rrStep = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_COMMISSION")
   {
      double d = StringToDouble(val);
      if(d >= 0) g_commissionPerLot = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_MAXWIN")
   {
      double d = StringToDouble(val);
      if(d >= 0) g_maxDailyWin = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_MAXLOSS")
   {
      double d = StringToDouble(val);
      if(d >= 0) g_maxDailyLoss = NormalizeDouble(d, 2);
   }
   else if(name == PANEL_PREFIX + "SET_MAXTRADES")
   {
      int v = (int)StringToInteger(val);
      if(v >= 0) g_maxTradesPerDay = v;
   }
   else if(name == PANEL_PREFIX + "SET_MAXLOSSES")
   {
      int v = (int)StringToInteger(val);
      if(v >= 0) g_maxLossesPerDay = v;
   }
   else if(name == PANEL_PREFIX + "SET_CLOSEDELAY")
   {
      int v = (int)StringToInteger(val);
      if(v >= 0) g_manualCloseDelaySec = v;
   }
   else if(name == PANEL_PREFIX + "SET_COOLDOWN")
   {
      int v = (int)StringToInteger(val);
      if(v >= 0) g_cooldownMinutes = v;
   }
   else if(name == PANEL_PREFIX + "SET_AUTOBE_TRIG")
   {
      double d = StringToDouble(val);
      if(d >= 0) g_autoBE_triggerPct = d;
   }
   else if(name == PANEL_PREFIX + "SET_AUTOBE_OFF")
   {
      double d = StringToDouble(val);
      g_autoBE_offsetPct = d;
   }
   else if(name == PANEL_PREFIX + "SET_PANELX")
   {
      int v = (int)StringToInteger(val);
      g_panelX = v;
      SaveGlobals();
      ObjectsDeleteAll(0, PANEL_PREFIX);
      CreatePanel();
      return;
   }
   else if(name == PANEL_PREFIX + "SET_PANELY")
   {
      int v = (int)StringToInteger(val);
      g_panelY = v;
      SaveGlobals();
      ObjectsDeleteAll(0, PANEL_PREFIX);
      CreatePanel();
      return;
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

   // Minimize / maximize / settings
   if(name == PANEL_PREFIX + "MINIMIZE")     { ToggleMinimize(); return; }
   if(name == PANEL_PREFIX + "SETTINGS")     { ToggleSettings(); return; }
   if(name == PANEL_PREFIX + "SET_BACK")     { ToggleSettings(); return; }

   if(name == PANEL_PREFIX + "SET_CLOSEFLOAT_TOGGLE")
   {
      g_closeOnFloatingLoss = !g_closeOnFloatingLoss;
      SaveGlobals();
      ObjectSetString(0,  name, OBJPROP_TEXT,    g_closeOnFloatingLoss ? "ON" : "OFF");
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, g_closeOnFloatingLoss ? C'15,110,15' : C'100,15,15');
      return;
   }

   if(name == PANEL_PREFIX + "SET_AUTOBE_TOGGLE")
   {
      g_autoBE_enabled = !g_autoBE_enabled;
      SaveGlobals();
      ObjectSetString(0,  name, OBJPROP_TEXT,    g_autoBE_enabled ? "ON" : "OFF");
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, g_autoBE_enabled ? C'15,110,15' : C'100,15,15');
      return;
   }

   // Lot size
   if(name == PANEL_PREFIX + "LOT_UP")       { ChangeLots( g_lotStep); RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "LOT_DOWN")     { ChangeLots(-g_lotStep); RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // Lot mode
   if(name == PANEL_PREFIX + "MODE_FIXED")   { g_lotMode = 0; SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "MODE_RISKPCT") { g_lotMode = 1; RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "MODE_RISKUSD") { g_lotMode = 2; RecalcLotsFromRisk(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // SL toggle + step buttons
   if(name == PANEL_PREFIX + "SL_TOGGLE")    { g_sl_active  = !g_sl_active;  UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "SL_UP")        { g_sl_pts  += g_slTpStep; RecalcLotsFromRisk(); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "SL_DOWN")      { g_sl_pts   = MathMax(g_slTpStep, g_sl_pts - g_slTpStep); RecalcLotsFromRisk(); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

   // TP1 toggle + step buttons (disabled while Use RR drives TP1)
   if(name == PANEL_PREFIX + "TP1_TOGGLE")   { g_tp1_active = !g_tp1_active; UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "TP1_LOCK")     { g_tp1_locked = !g_tp1_locked; SnapshotTPLock(); UpdatePanel(); return; }
   if(name == PANEL_PREFIX + "TP1_UP")       { if(!g_useRR && !g_tp1_locked) { g_tp1_pts += g_slTpStep; SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); } return; }
   if(name == PANEL_PREFIX + "TP1_DOWN")     { if(!g_useRR && !g_tp1_locked) { g_tp1_pts  = MathMax(0, g_tp1_pts - g_slTpStep); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); } return; }

   // Use RR toggle + step buttons
   if(name == PANEL_PREFIX + "RR_TOGGLE")    { g_useRR = !g_useRR; RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "RR_UP")        { g_rr = NormalizeDouble(g_rr + g_rrStep, 2); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }
   if(name == PANEL_PREFIX + "RR_DOWN")      { g_rr = NormalizeDouble(MathMax(0, g_rr - g_rrStep), 2); RecalcTPFromRR(); SaveGlobals(); UpdatePanel(); UpdatePreviewLines(); return; }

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
   g_lots = MathMax(g_minLots, MathMin(g_maxLots, g_lots));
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
   double commission = lots * g_commissionPerLot;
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
   if(!g_useRR || g_tp1_locked) return;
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
   double raw = risk / (g_sl_pts * vpp + g_commissionPerLot);
   raw = MathFloor(raw / ls) * ls;
   raw = MathMax(lmn, MathMin(lmx, raw));
   raw = MathMax(g_minLots, MathMin(g_maxLots, raw));
   g_lots = NormalizeDouble(raw, 2);
}

void ExecuteBuy()
{
   if(g_tradingBlocked || IsCooldownActive()) return;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double pt  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double sl  = (g_sl_active  && g_sl_pts  > 0) ? ask - g_sl_pts  * pt : 0;
   double tp  = (g_tp1_active && g_tp1_pts > 0) ? ask + g_tp1_pts * pt : 0;
   trade.Buy(g_lots, _Symbol, ask, sl, tp, "OM Buy");
}

void ExecuteSell()
{
   if(g_tradingBlocked || IsCooldownActive()) return;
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

// Several same-side positions -> treat them as one combined position at their
// volume-weighted average entry, so all legs share one breakeven level instead
// of each closing at its own entry (which would leave partial profit/loss).
// In profit -> lock SL at that level (classic BE). In drawdown, moving SL
// there would instantly stop out at a loss, so instead park TP there: the
// group closes flat if price recovers, instead of running the loss further.
void SetBreakEven(ENUM_POSITION_TYPE type)
{
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt;

   double sumVolPrice = 0, sumVol = 0;
   for(int i = PositionsTotal()-1; i >= 0; i--)
      if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol && posInfo.PositionType() == type)
      {
         sumVolPrice += posInfo.Volume() * posInfo.PriceOpen();
         sumVol      += posInfo.Volume();
      }
   if(sumVol <= 0) return;
   double avgOpen = sumVolPrice / sumVol;

   bool inProfit = (type == POSITION_TYPE_BUY) ? (bid > avgOpen) : (ask < avgOpen);
   double newSL = 0, newTP = 0;

   if(inProfit)
   {
      newSL = (type == POSITION_TYPE_BUY) ? avgOpen + g_be_offset * pt : avgOpen - g_be_offset * pt;
      // broker rejects stops closer than SYMBOL_TRADE_STOPS_LEVEL to current market price
      if(type == POSITION_TYPE_BUY  && bid - newSL < minDist) newSL = bid - minDist;
      if(type == POSITION_TYPE_SELL && newSL - ask < minDist) newSL = ask + minDist;
      newSL = NormalizeDouble(newSL, _Digits);
   }
   else
   {
      newTP = (type == POSITION_TYPE_BUY) ? avgOpen + g_be_offset * pt : avgOpen - g_be_offset * pt;
      if(type == POSITION_TYPE_BUY  && newTP - bid < minDist) newTP = bid + minDist;
      if(type == POSITION_TYPE_SELL && ask - newTP < minDist) newTP = ask - minDist;
      newTP = NormalizeDouble(newTP, _Digits);
   }

   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      if(!posInfo.SelectByIndex(i) || posInfo.Symbol() != _Symbol || posInfo.PositionType() != type) continue;

      double sl = inProfit ? newSL : posInfo.StopLoss();
      double tp = inProfit ? posInfo.TakeProfit() : newTP;
      if(posInfo.StopLoss() == sl && posInfo.TakeProfit() == tp) continue; // no-op, broker rejects it
      if(!trade.PositionModify(posInfo.Ticket(), sl, tp))
         Print("SetBreakEven: ticket #", posInfo.Ticket(), " modify failed, retcode=",
               trade.ResultRetcode(), " (", trade.ResultRetcodeDescription(), ")");
   }
}

//+------------------------------------------------------------------+
//| TP1_LOCK: freeze the TP of currently-open position(s) so it     |
//| can't drift — via panel buttons, RR recalcs, or a manual drag   |
//| of the TP line in the terminal.                                  |
//+------------------------------------------------------------------+
void SnapshotTPLock()
{
   ArrayResize(g_lockTickets, 0);
   ArrayResize(g_lockTPs, 0);
   if(!g_tp1_locked) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!posInfo.SelectByIndex(i) || posInfo.Symbol() != _Symbol) continue;
      double tp = posInfo.TakeProfit();
      if(tp <= 0) continue;
      int n = ArraySize(g_lockTickets);
      ArrayResize(g_lockTickets, n + 1);
      ArrayResize(g_lockTPs, n + 1);
      g_lockTickets[n] = posInfo.Ticket();
      g_lockTPs[n]      = tp;
   }
}

void EnforceTPLock()
{
   if(!g_tp1_locked || ArraySize(g_lockTickets) == 0) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!posInfo.SelectByIndex(i) || posInfo.Symbol() != _Symbol) continue;
      ulong ticket = posInfo.Ticket();
      for(int j = 0; j < ArraySize(g_lockTickets); j++)
      {
         if(g_lockTickets[j] != ticket) continue;
         double curTP = posInfo.TakeProfit();
         if(MathAbs(curTP - g_lockTPs[j]) > _Point/2)
         {
            if(!trade.PositionModify(ticket, posInfo.StopLoss(), g_lockTPs[j]))
               Print("EnforceTPLock: ticket #", ticket, " restore failed, retcode=",
                     trade.ResultRetcode(), " (", trade.ResultRetcodeDescription(), ")");
         }
         break;
      }
   }
}

//+------------------------------------------------------------------+
//| Auto break-even: once price has travelled InpAutoBE_TriggerPct % |
//| of the entry->TP distance, move SL to lock InpAutoBE_OffsetPct % |
//| of that same distance as profit (covers spread/commission).      |
//| Runs every tick/timer tick; skips positions with no TP set, and  |
//| never moves SL backwards once already at/beyond the BE level.    |
//+------------------------------------------------------------------+
void CheckAutoBreakEven()
{
   if(!g_autoBE_enabled) return;
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(bid <= 0 || ask <= 0) return;
   double pt = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!posInfo.SelectByIndex(i) || posInfo.Symbol() != _Symbol) continue;

      double open = posInfo.PriceOpen();
      double tp   = posInfo.TakeProfit();
      double sl   = posInfo.StopLoss();
      if(tp <= 0) continue;

      double dist, traveled, newSL;
      if(posInfo.PositionType() == POSITION_TYPE_BUY)
      {
         dist = tp - open;
         if(dist <= 0) continue;
         traveled = bid - open;
         if(traveled / dist * 100.0 < g_autoBE_triggerPct) continue;
         newSL = open + dist * g_autoBE_offsetPct / 100.0;
         if(bid - newSL < minDist) newSL = bid - minDist; // broker min-distance floor
         newSL = NormalizeDouble(newSL, _Digits);
         if(sl != 0 && sl >= newSL) continue;
      }
      else if(posInfo.PositionType() == POSITION_TYPE_SELL)
      {
         dist = open - tp;
         if(dist <= 0) continue;
         traveled = open - ask;
         if(traveled / dist * 100.0 < g_autoBE_triggerPct) continue;
         newSL = open - dist * g_autoBE_offsetPct / 100.0;
         if(newSL - ask < minDist) newSL = ask + minDist; // broker min-distance floor
         newSL = NormalizeDouble(newSL, _Digits);
         if(sl != 0 && sl <= newSL) continue;
      }
      else continue;

      if(!trade.PositionModify(posInfo.Ticket(), newSL, tp))
         Print("CheckAutoBreakEven: ticket #", posInfo.Ticket(), " modify failed, retcode=",
               trade.ResultRetcode(), " (", trade.ResultRetcodeDescription(), ")");
   }
}

//+------------------------------------------------------------------+
//| Drag-to-limit: drag the floating LIMIT button onto the chart.    |
//| Drop below Ask = BUY LIMIT, drop above Bid = SELL LIMIT.         |
//| Lots / SL / TP come from the current panel settings.             |
//| Cancel: Esc, right click, or drop back onto the button / panel.  |
//+------------------------------------------------------------------+
void CreateFloatButton()
{
   CreateRect(FLOAT_PREFIX+"GRIP", g_floatX, g_floatY, FLOAT_GRIP_W, FLOAT_H, C'60,60,80', C'100,100,130');
   CreateRect(FLOAT_PREFIX+"BTN",  g_floatX+FLOAT_GRIP_W, g_floatY, FLOAT_BTN_W, FLOAT_H, C'90,60,150', C'150,120,210');
   CreateCenteredLabel(FLOAT_PREFIX+"GRIP_TXT", g_floatX+FLOAT_GRIP_W/2, g_floatY+FLOAT_H/2, "::", clrSilver, 10);
   CreateCenteredLabel(FLOAT_PREFIX+"BTN_TXT",  g_floatX+FLOAT_GRIP_W+FLOAT_BTN_W/2, g_floatY+FLOAT_H/2, "DRAG LIMIT", clrWhite, 9);
}

bool InRect(int x, int y, int rx, int ry, int rw, int rh)
{
   return x >= rx && x < rx + rw && y >= ry && y < ry + rh;
}

bool IsOverPanel(int x, int y)
{
   int h = g_minimized ? 30 : (g_settingsOpen ? SETTINGS_H : PANEL_H);
   return InRect(x, y, g_panelX, g_panelY, PANEL_W, h);
}

void HandleMouseMove(int x, int y, int flags)
{
   bool leftDown  = (flags & 1) != 0;
   bool rightDown = (flags & 2) != 0;
   bool pressed   = leftDown && !g_mouseWasDown;
   g_mouseWasDown = leftDown;

   bool overGrip = InRect(x, y, g_floatX, g_floatY, FLOAT_GRIP_W, FLOAT_H);
   bool overBtn  = InRect(x, y, g_floatX+FLOAT_GRIP_W, g_floatY, FLOAT_BTN_W, FLOAT_H);

   if(g_dragMode == DRAG_NONE)
   {
      // disable chart scrolling already on hover, otherwise the chart moves with the drag
      if(!leftDown)
         ChartSetInteger(0, CHART_MOUSE_SCROLL, (overGrip || overBtn) ? false : g_scrollDefault);
      if(!pressed || (!overGrip && !overBtn)) return;

      if(overGrip)
      {
         g_dragMode = DRAG_BUTTON;
         g_grabDX = x - g_floatX;
         g_grabDY = y - g_floatY;
      }
      else
      {
         if(g_tradingBlocked || IsCooldownActive())
         {
            Print("Drag limit: trading is blocked (daily limit or cooldown)");
            return;
         }
         g_dragMode = DRAG_ORDER;
      }
      ChartSetInteger(0, CHART_MOUSE_SCROLL, false);
      return;
   }

   if(g_dragMode == DRAG_BUTTON)
   {
      g_floatX = MathMax(0, x - g_grabDX);
      g_floatY = MathMax(0, y - g_grabDY);
      CreateFloatButton();
      if(!leftDown) { EndDrag(); SaveGlobals(); }
      ChartRedraw();
      return;
   }

   // DRAG_ORDER
   if(rightDown) { EndDrag(); return; }

   int sub = 0;
   datetime t = 0;
   double price = 0;
   bool valid = !overGrip && !overBtn && !IsOverPanel(x, y)
                && ChartXYToTimePrice(0, x, y, sub, t, price) && sub == 0;
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(valid && tick > 0) price = NormalizeDouble(MathRound(price / tick) * tick, _Digits);

   if(!leftDown)
   {
      EndDrag();
      if(valid) PlaceLimitOrder(price);
      return;
   }

   if(valid) DrawDragPreview(x, price);
   else      ObjectsDeleteAll(0, DRAG_PREFIX);
   ChartRedraw();
}

void EndDrag()
{
   g_dragMode = DRAG_NONE;
   ObjectsDeleteAll(0, DRAG_PREFIX);
   ChartSetInteger(0, CHART_MOUSE_SCROLL, g_scrollDefault);
   ChartRedraw();
}

// +1 = buy limit, -1 = sell limit, 0 = price inside spread / too close to market
int LimitDirection(double price)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(price < ask && ask - price >= minDist) return 1;
   if(price > bid && price - bid >= minDist) return -1;
   return 0;
}

void DrawDragLevel(string id, int x, double price, color clr, ENUM_LINE_STYLE style, string text)
{
   string line = DRAG_PREFIX + id;
   string lbl  = DRAG_PREFIX + id + "_TXT";
   if(ObjectFind(0, line) < 0) ObjectCreate(0, line, OBJ_HLINE, 0, 0, price);
   ObjectSetDouble(0, line, OBJPROP_PRICE, price);
   ObjectSetInteger(0, line, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, line, OBJPROP_STYLE, style);
   ObjectSetInteger(0, line, OBJPROP_SELECTABLE, false);

   int lx = 0, ly = 0;
   datetime t = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(!ChartTimePriceToXY(0, 0, t, price, lx, ly)) { DeleteObj(lbl); return; }
   CreateLabel(lbl, x + 20, ly - 16, text + "  " + DoubleToString(price, _Digits), clr, 9);
}

void DrawDragPreview(int x, double price)
{
   int dir = LimitDirection(price);
   if(dir == 0)
   {
      ObjectsDeleteAll(0, DRAG_PREFIX);
      DrawDragLevel("ENTRY", x, price, clrGray, STYLE_SOLID, "TOO CLOSE TO PRICE");
      return;
   }

   DrawDragLevel("ENTRY", x, price, dir > 0 ? g_buyColor : g_sellColor, STYLE_SOLID,
                 (dir > 0 ? "BUY LIMIT " : "SELL LIMIT ") + DoubleToString(g_lots, 2));

   if(g_sl_active && g_sl_pts > 0)
      DrawDragLevel("SL", x, price - dir * g_sl_pts * _Point, clrRed, STYLE_DASH,
                    "SL -$" + DoubleToString(CalcUSD(g_lots, g_sl_pts), 2));
   else { DeleteObj(DRAG_PREFIX+"SL"); DeleteObj(DRAG_PREFIX+"SL_TXT"); }

   if(g_tp1_active && g_tp1_pts > 0)
      DrawDragLevel("TP", x, price + dir * g_tp1_pts * _Point, clrLime, STYLE_DASH,
                    "TP +$" + DoubleToString(CalcUSD(g_lots, g_tp1_pts, false), 2));
   else { DeleteObj(DRAG_PREFIX+"TP"); DeleteObj(DRAG_PREFIX+"TP_TXT"); }
}

void PlaceLimitOrder(double price)
{
   if(g_tradingBlocked || IsCooldownActive()) return;
   int dir = LimitDirection(price);
   if(dir == 0) { Print("Drag limit: price ", DoubleToString(price, _Digits), " is too close to market"); return; }

   double sl = (g_sl_active  && g_sl_pts  > 0) ? NormalizeDouble(price - dir * g_sl_pts  * _Point, _Digits) : 0;
   double tp = (g_tp1_active && g_tp1_pts > 0) ? NormalizeDouble(price + dir * g_tp1_pts * _Point, _Digits) : 0;

   bool sent = (dir > 0)
      ? trade.BuyLimit(g_lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, "OM Buy Limit")
      : trade.SellLimit(g_lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, "OM Sell Limit");

   uint rc = trade.ResultRetcode();
   if(!sent || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
      Alert("Limit order failed: ", trade.ResultRetcodeDescription(), " (", rc, ")");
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

void ToggleSettings()
{
   g_settingsOpen = !g_settingsOpen;
   g_minimized    = false;
   ObjectsDeleteAll(0, PANEL_PREFIX);
   CreatePanel();
   if(!g_settingsOpen)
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

   // BUY lines: shown only when preview is ON, no open position (either side), trading not blocked
   bool inPosition = g_hasOpenBuy || g_hasOpenSell;
   bool drawBuy = g_showPreviewBuy && !inPosition && !g_tradingBlocked;

   if(drawBuy && g_sl_active && g_sl_pts > 0)
      DrawLineWithUSD(SL_LINE_BUY, SL_TXT_BUY, ask - g_sl_pts*pt, clrRed, STYLE_DASH,
         "SL BUY  -$" + DoubleToString(rUSD,2) + "  [" + IntegerToString(g_sl_pts) + "pts]");
   else DeleteLinePair(SL_LINE_BUY, SL_TXT_BUY);

   if(drawBuy && g_tp1_active && g_tp1_pts > 0)
      DrawLineWithUSD(TP1_LINE_BUY, TP1_TXT_BUY, ask + g_tp1_pts*pt, clrLime, STYLE_DASH,
         "TP1 BUY  +$" + DoubleToString(t1,2) + "  " + DoubleToString(rr1,2) + "R  [" + IntegerToString(g_tp1_pts) + "pts]");
   else DeleteLinePair(TP1_LINE_BUY, TP1_TXT_BUY);

   // SELL lines: same rule as BUY
   bool drawSell = g_showPreviewSell && !inPosition && !g_tradingBlocked;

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
   ObjectsDeleteAll(0, FLOAT_PREFIX);
   DeleteObj(INFO_NAME);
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
   int px = g_panelX;
   int py = g_panelY;
   int pw = PANEL_W;
   int bodyH = g_settingsOpen ? SETTINGS_H : PANEL_H;
   int bgH = g_minimized ? 30 : bodyH;

   CreateRect(PANEL_PREFIX + "BG", px, py, pw, bgH, g_panelBg, C'60,60,80');
   CreateRect(PANEL_PREFIX + "TITLE_BG", px, py, pw, 28, C'20,20,30', C'80,80,100');
   CreateLabel(PANEL_PREFIX + "TITLE", px + pw/2 - 90, py + 7, g_settingsOpen ? "SETTINGS" : "ORDERS MANAGEMENT", clrWhite, 10);

   string minTxt = g_minimized ? "[+]" : "[-]";
   CreateButton(PANEL_PREFIX + "MINIMIZE", px + pw - MARGIN - 32, py + 2, 32, 24, minTxt, C'35,35,55', clrSilver, 10);
   CreateButton(PANEL_PREFIX + "SETTINGS", px + pw - MARGIN - 32 - 36, py + 2, 34, 24, g_settingsOpen ? "<" : "SET", C'35,35,55', clrSilver, 9);

   if(g_minimized) { g_panelInit = false; ChartRedraw(); return; }

   if(g_settingsOpen) CreateSettingsBody(px, py, pw);
   else CreatePanelBody(px, py, pw);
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
   int lockW = 36;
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
   CreateButton(PANEL_PREFIX + "TP1_LOCK",  togX-lockW-2,                          y, lockW, BTN_SM_H, "UNLK", C'60,60,15', clrWhite, 7);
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
   CreateButton(PANEL_PREFIX + "BUY",  px+MARGIN,          y, halfW, BTN_H*2, "BUY",  g_buyColor,  clrWhite, 14);
   CreateButton(PANEL_PREFIX + "SELL", px+MARGIN*2+halfW,  y, halfW, BTN_H*2, "SELL", g_sellColor, clrWhite, 14);
   y += BTN_H*2 + 2;
   CreateLabel(PANEL_PREFIX + "BUY_PRICE",  px+MARGIN+4,          y, "", clrSilver, 7, "Arial");
   CreateLabel(PANEL_PREFIX + "SELL_PRICE", px+MARGIN*2+halfW+4,  y, "", clrSilver, 7, "Arial");
   y += 13 + MARGIN;

   //--- ONE CLICK CLOSE
   CreateLabel(PANEL_PREFIX + "SEC3", px+MARGIN, y, "──── ONE CLICK CLOSE ─────────────", C'80,80,100', 7, "Arial");
   y += 14;
   int thirdW = (pw - MARGIN*4) / 3;
   CreateButton(PANEL_PREFIX + "CLOSE_BUY",    px+MARGIN,             y, thirdW, BTN_H, "CLOSE BUY",   g_buyColor,  clrWhite, 8);
   CreateButton(PANEL_PREFIX + "CLOSE_SELL",   px+MARGIN*2+thirdW,    y, thirdW, BTN_H, "CLOSE SELL",  g_sellColor, clrWhite, 8);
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

   CreateButton(PANEL_PREFIX + "BE_BUY",  px+MARGIN,          y, halfW, BTN_H, "BE BUY",  g_buyColor,  clrWhite, 9);
   CreateButton(PANEL_PREFIX + "BE_SELL", px+MARGIN*2+halfW,  y, halfW, BTN_H, "BE SELL", g_sellColor, clrWhite, 9);
}

//+------------------------------------------------------------------+
//| Settings screen (toggled via the SET / < button in the title bar)|
//+------------------------------------------------------------------+
void CreateSettingsBody(int px, int py, int pw)
{
   int y = py + 34;
   int editX = px + MARGIN + 160;
   int editW = 90;
   int rowH  = 26;

   CreateLabel(PANEL_PREFIX+"SET_HINT", px+MARGIN, y, "Edit a field, press Enter to apply", clrSilver, 7, "Arial");
   y += 16;

   CreateLabel(PANEL_PREFIX+"SET_LBL_MINLOTS", px+MARGIN, y+4, "Min lots", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_MINLOTS", editX, y, editW, EDIT_H, DoubleToString(g_minLots,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_MAXLOTS", px+MARGIN, y+4, "Max lots", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_MAXLOTS", editX, y, editW, EDIT_H, DoubleToString(g_maxLots,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_LOTSTEP", px+MARGIN, y+4, "Lot step (default)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_LOTSTEP", editX, y, editW, EDIT_H, DoubleToString(g_lotStep,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_SLTPSTEP", px+MARGIN, y+4, "SL/TP step (pts)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_SLTPSTEP", editX, y, editW, EDIT_H, IntegerToString(g_slTpStep), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_RRSTEP", px+MARGIN, y+4, "RR step", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_RRSTEP", editX, y, editW, EDIT_H, DoubleToString(g_rrStep,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_COMM", px+MARGIN, y+4, "Commission/lot ($)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_COMMISSION", editX, y, editW, EDIT_H, DoubleToString(g_commissionPerLot,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH + 6;

   CreateLabel(PANEL_PREFIX+"SET_SECAUTOBE", px+MARGIN, y, "──── AUTO BREAK EVEN ─────────────", C'80,80,100', 7, "Arial");
   y += 16;

   CreateLabel(PANEL_PREFIX+"SET_LBL_AUTOBE", px+MARGIN, y+4, "Auto SL to breakeven", clrSilver, 9, "Arial");
   CreateButton(PANEL_PREFIX+"SET_AUTOBE_TOGGLE", editX, y, editW, BTN_SM_H,
      g_autoBE_enabled ? "ON" : "OFF", g_autoBE_enabled ? C'15,110,15' : C'100,15,15', clrWhite, 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_AUTOBETRIG", px+MARGIN, y+4, "Trigger: % path to TP", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_AUTOBE_TRIG", editX, y, editW, EDIT_H, DoubleToString(g_autoBE_triggerPct,1), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_AUTOBEOFF", px+MARGIN, y+4, "Offset: % of TP dist. locked", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_AUTOBE_OFF", editX, y, editW, EDIT_H, DoubleToString(g_autoBE_offsetPct,1), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH + 6;

   CreateLabel(PANEL_PREFIX+"SET_SEC1", px+MARGIN, y, "──── DAILY RISK LIMITS ───────────", C'80,80,100', 7, "Arial");
   y += 16;

   CreateLabel(PANEL_PREFIX+"SET_LBL_MAXWIN", px+MARGIN, y+4, "Max daily win $ (0=off)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_MAXWIN", editX, y, editW, EDIT_H, DoubleToString(g_maxDailyWin,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_MAXLOSS", px+MARGIN, y+4, "Max daily loss $ (0=off)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_MAXLOSS", editX, y, editW, EDIT_H, DoubleToString(g_maxDailyLoss,2), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_MAXTRADES", px+MARGIN, y+4, "Max trades/day (0=off)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_MAXTRADES", editX, y, editW, EDIT_H, IntegerToString(g_maxTradesPerDay), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_MAXLOSSES", px+MARGIN, y+4, "Max losses/day (0=off)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_MAXLOSSES", editX, y, editW, EDIT_H, IntegerToString(g_maxLossesPerDay), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_CLOSEDELAY", px+MARGIN, y+4, "Manual close delay (s)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_CLOSEDELAY", editX, y, editW, EDIT_H, IntegerToString(g_manualCloseDelaySec), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_CLOSEFLOAT", px+MARGIN, y+4, "Close on floating loss", clrSilver, 9, "Arial");
   CreateButton(PANEL_PREFIX+"SET_CLOSEFLOAT_TOGGLE", editX, y, editW, BTN_SM_H,
      g_closeOnFloatingLoss ? "ON" : "OFF", g_closeOnFloatingLoss ? C'15,110,15' : C'100,15,15', clrWhite, 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_COOLDOWN", px+MARGIN, y+4, "Cooldown after close (min)", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_COOLDOWN", editX, y, editW, EDIT_H, IntegerToString(g_cooldownMinutes), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH + 6;

   CreateLabel(PANEL_PREFIX+"SET_SEC2", px+MARGIN, y, "──── PANEL POSITION ──────────────", C'80,80,100', 7, "Arial");
   y += 16;

   CreateLabel(PANEL_PREFIX+"SET_LBL_PANELX", px+MARGIN, y+4, "Panel X", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_PANELX", editX, y, editW, EDIT_H, IntegerToString(g_panelX), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH;

   CreateLabel(PANEL_PREFIX+"SET_LBL_PANELY", px+MARGIN, y+4, "Panel Y", clrSilver, 9, "Arial");
   CreateEdit(PANEL_PREFIX+"SET_PANELY", editX, y, editW, EDIT_H, IntegerToString(g_panelY), C'15,15,25', clrWhite, C'60,60,90', 9);
   y += rowH + 10;

   CreateButton(PANEL_PREFIX+"SET_BACK", px+MARGIN, y, pw-2*MARGIN, BTN_H, "< BACK TO TRADING PANEL", C'40,40,60', clrWhite, 9);
}

//+------------------------------------------------------------------+
//| Full panel update (called from button clicks / edit commits)     |
//+------------------------------------------------------------------+
// Independent of the panel: stays visible when it is collapsed or in settings view.
void UpdateSizeInfo()
{
   double rUSD   = g_sl_active ? CalcUSD(g_lots, g_sl_pts) : 0;
   double margin = CalcMarginUSD(g_lots);
   string info = "Size " + DoubleToString(g_lots, 2) + " lots   Margin $" + DoubleToString(margin, 2) +
                 "   Risk -$" + DoubleToString(rUSD, 2) + "   SL " + IntegerToString(g_sl_pts) + "pts";
   string infoName = INFO_NAME;
   if(ObjectFind(0, infoName) < 0)
   {
      ObjectCreate(0, infoName, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, infoName, OBJPROP_CORNER,     CORNER_RIGHT_LOWER);
      ObjectSetInteger(0, infoName, OBJPROP_ANCHOR,     ANCHOR_RIGHT_LOWER);
      ObjectSetInteger(0, infoName, OBJPROP_XDISTANCE,  15);
      ObjectSetInteger(0, infoName, OBJPROP_YDISTANCE,  15);
      ObjectSetString(0,  infoName, OBJPROP_FONT,       "Arial Bold");
      ObjectSetInteger(0, infoName, OBJPROP_FONTSIZE,   11);
      ObjectSetInteger(0, infoName, OBJPROP_COLOR,      clrAqua);
      ObjectSetInteger(0, infoName, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, infoName, OBJPROP_BACK,       false);
   }
   ObjectSetString(0, infoName, OBJPROP_TEXT, info);
}

void UpdatePanel()
{
   UpdateSizeInfo();
   if(!g_panelInit || g_settingsOpen) return;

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
   int rxStart = g_panelX + 214;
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
   ObjectSetString(0,  PANEL_PREFIX+"TP1_LOCK",   OBJPROP_TEXT,    g_tp1_locked ? "LOCK" : "UNLK");
   ObjectSetInteger(0, PANEL_PREFIX+"TP1_LOCK",   OBJPROP_BGCOLOR, g_tp1_locked ? C'150,110,15' : C'60,60,15');

   //--- Dim edit text when row inactive
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_SL",  OBJPROP_COLOR, g_sl_active  ? clrOrangeRed : clrDimGray);
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_TP1", OBJPROP_COLOR, g_tp1_active ? ((g_useRR || g_tp1_locked) ? clrDimGray : clrLime) : clrDimGray);
   ObjectSetInteger(0, PANEL_PREFIX+"EDIT_TP1", OBJPROP_READONLY, g_useRR || g_tp1_locked);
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
   // Preview buttons: dim while any position is open (lines auto-hidden)
   bool pbDimmed = g_hasOpenBuy || g_hasOpenSell;
   ObjectSetString(0,  PANEL_PREFIX+"PREVIEW_BUY",  OBJPROP_TEXT,
      g_showPreviewBuy ? "PREVIEW BUY  [ON]" : "PREVIEW BUY  [OFF]");
   ObjectSetInteger(0, PANEL_PREFIX+"PREVIEW_BUY",  OBJPROP_BGCOLOR,
      pbDimmed ? C'15,30,50' : (g_showPreviewBuy ? C'20,70,130' : C'40,40,60'));

   bool psDimmed = pbDimmed;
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
   if(!g_panelInit || g_settingsOpen) return;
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
   if(!g_panelInit || g_settingsOpen) return;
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
