-- ============================================================
-- Lane Profitability Analysis: Nov 1 2025 – Mar 3 2026
-- Table: datahub.otp_reports (+ datahub.routes for R2)
-- Built by Jordan | Generated 2026-03-03
--
-- INCLUSION RULES (shared across all reports):
--   (shipmentStatus IN ('Complete','canceled') OR accessorialType = 'TONU')
--   Canceled rows: revenue/cost counted only where pickLocationName = dropLocationName
--   Exclude: Storage equipment, NULL/empty startMarket or endMarket
--   Date filter: STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
--
-- KEY DECISIONS:
--   - Profit = revenueAllocationNumber - costAllocationNumber (NOT profitNumber — known data quality issues)
--   - Revenue/cost summed across ALL rows (YES + NO) via row-level allocation
--     (LTL multi-leg: YES row lane ≠ NO row lanes, so no double-counting by lane)
--   - shipment_count = mainShipment='YES' + shipmentStatus='Complete' only (order-level customer count)
--   - TONU rows put FIRST in CASE statements to ensure inclusion regardless of status
--   - routes.costAllocation cast to DECIMAL(10,2) — stored as VARCHAR
-- ============================================================


-- ============================================================
-- REPORT 1: Lane P&L Summary (all lanes, ordered profit ASC)
-- ============================================================
WITH base AS (
    SELECT
        CONCAT(startMarket, ' → ', endMarket)       AS lane,
        mainShipment,
        shipmentStatus,
        accessorialType,
        pickLocationName,
        dropLocationName,
        pickWindowFrom,
        -- Row-level revenue: TONU first (included regardless of status), then Complete, then canceled crossdock
        CASE
            WHEN accessorialType = 'TONU'                                                            THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                                         THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName                 THEN COALESCE(revenueAllocationNumber, 0)
            ELSE 0
        END AS row_revenue,
        -- Row-level cost: same logic
        CASE
            WHEN accessorialType = 'TONU'                                                            THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                                         THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName                 THEN COALESCE(costAllocationNumber, 0)
            ELSE 0
        END AS row_cost
    FROM otp_reports
    WHERE (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
      AND startMarket IS NOT NULL AND startMarket != ''
      AND endMarket   IS NOT NULL AND endMarket   != ''
      AND (equipment != 'Storage' OR equipment IS NULL)
      AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
)
SELECT
    lane,
    -- Shipment count: order-level completed shipments only
    COUNT(CASE WHEN mainShipment = 'YES' AND shipmentStatus = 'Complete' THEN 1 END)
        AS shipment_count,

    ROUND(SUM(row_revenue), 2)                                                              AS total_revenue,
    ROUND(SUM(row_cost),    2)                                                              AS total_cost,
    ROUND(SUM(row_revenue) - SUM(row_cost), 2)                                              AS profit,
    ROUND(
        (SUM(row_revenue) - SUM(row_cost)) / NULLIF(SUM(row_revenue), 0) * 100, 2
    )                                                                                       AS margin_pct,

    -- Averages over completed mainShipment=YES rows; NULL for TONU-only lanes (intentional)
    ROUND(
        SUM(row_revenue) /
        NULLIF(COUNT(CASE WHEN mainShipment = 'YES' AND shipmentStatus = 'Complete' THEN 1 END), 0),
    2)                                                                                      AS avg_rev_per_shipment,
    ROUND(
        SUM(row_cost) /
        NULLIF(COUNT(CASE WHEN mainShipment = 'YES' AND shipmentStatus = 'Complete' THEN 1 END), 0),
    2)                                                                                      AS avg_cost_per_shipment,

    -- TONU breakdown
    COUNT(CASE WHEN accessorialType = 'TONU' THEN 1 END)                                   AS tonu_count,
    ROUND(SUM(CASE WHEN accessorialType = 'TONU' THEN row_cost ELSE 0 END), 2)             AS tonu_cost,

    -- Flag: TONU cost > 20% of total lane cost
    CASE
        WHEN SUM(row_cost) = 0                                                              THEN 'N/A'
        WHEN SUM(CASE WHEN accessorialType = 'TONU' THEN row_cost ELSE 0 END)
             / NULLIF(SUM(row_cost), 0) > 0.20                                             THEN 'YES'
        ELSE 'NO'
    END                                                                                     AS high_tonu_cost_flag

FROM base
GROUP BY lane
ORDER BY profit ASC;


-- ============================================================
-- REPORT 2: Negative-Margin Lanes — Carrier Breakdown
--   JOIN routes ON loadId = routeId
--   Route cost from routes (source of truth for carrier cost)
--   Revenue from otp_reports
--   Pre-aggregate otp_reports by (lane, loadId) before joining routes
--   to avoid multiplying route cost across multi-row loadIds
-- ============================================================
WITH base AS (
    SELECT
        loadId,
        CONCAT(startMarket, ' → ', endMarket)                                              AS lane,
        mainShipment,
        shipmentStatus,
        accessorialType,
        pickLocationName,
        dropLocationName,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(revenueAllocationNumber, 0)
            ELSE 0
        END AS row_revenue,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(costAllocationNumber, 0)
            ELSE 0
        END AS row_cost
    FROM otp_reports
    WHERE (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
      AND startMarket IS NOT NULL AND startMarket != ''
      AND endMarket   IS NOT NULL AND endMarket   != ''
      AND (equipment != 'Storage' OR equipment IS NULL)
      AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
),
lane_summary AS (
    SELECT
        lane,
        SUM(row_revenue) - SUM(row_cost)                                                   AS profit
    FROM base
    GROUP BY lane
),
negative_lanes AS (
    SELECT lane FROM lane_summary WHERE profit < 0
),
-- Pre-aggregate otp_reports by (lane, loadId): one row per load on negative lanes.
-- This ensures joining to routes (one row per routeId) is a clean 1:1, no cost multiplication.
otp_by_load AS (
    SELECT
        b.lane,
        b.loadId,
        SUM(b.row_revenue)                                                                  AS load_revenue,
        COUNT(CASE WHEN b.mainShipment = 'YES' AND b.shipmentStatus = 'Complete' THEN 1 END)
                                                                                            AS load_shipment_count
    FROM base b
    INNER JOIN negative_lanes nl ON b.lane = nl.lane
    WHERE b.loadId IS NOT NULL AND b.loadId != ''
    GROUP BY b.lane, b.loadId
)
SELECT
    obl.lane,
    r.carrierName,
    COUNT(DISTINCT obl.loadId)                                                              AS route_count,
    SUM(obl.load_shipment_count)                                                            AS shipment_count,
    ROUND(SUM(CAST(r.costAllocation AS DECIMAL(10,2))), 2)                                 AS total_carrier_cost,
    ROUND(SUM(obl.load_revenue), 2)                                                         AS total_revenue_on_lane,
    ROUND(SUM(obl.load_revenue) - SUM(CAST(r.costAllocation AS DECIMAL(10,2))), 2)         AS profit,
    ROUND(
        SUM(CAST(r.costAllocation AS DECIMAL(10,2))) / NULLIF(COUNT(DISTINCT obl.loadId), 0),
    2)                                                                                      AS avg_cost_per_route
FROM otp_by_load obl
INNER JOIN routes r ON obl.loadId = r.routeId
WHERE r.carrierName IS NOT NULL AND r.carrierName != ''
GROUP BY obl.lane, r.carrierName
ORDER BY profit ASC;


-- ============================================================
-- REPORT 3: Negative-Margin Lanes — Client Breakdown
--   Pure otp_reports, same inclusion rules
--   Scoped to lanes with profit < 0 from Report 1 logic
-- ============================================================
WITH base AS (
    SELECT
        CONCAT(startMarket, ' → ', endMarket)                                              AS lane,
        clientName,
        mainShipment,
        shipmentStatus,
        accessorialType,
        pickLocationName,
        dropLocationName,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(revenueAllocationNumber, 0)
            ELSE 0
        END AS row_revenue,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(costAllocationNumber, 0)
            ELSE 0
        END AS row_cost
    FROM otp_reports
    WHERE (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
      AND startMarket IS NOT NULL AND startMarket != ''
      AND endMarket   IS NOT NULL AND endMarket   != ''
      AND (equipment != 'Storage' OR equipment IS NULL)
      AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
),
lane_profits AS (
    SELECT lane, SUM(row_revenue) - SUM(row_cost) AS profit
    FROM base
    GROUP BY lane
),
negative_lanes AS (
    SELECT lane FROM lane_profits WHERE profit < 0
)
SELECT
    b.lane,
    b.clientName,
    COUNT(CASE WHEN b.mainShipment = 'YES' AND b.shipmentStatus = 'Complete' THEN 1 END)  AS shipment_count,
    ROUND(SUM(b.row_revenue), 2)                                                            AS total_revenue,
    ROUND(SUM(b.row_cost),    2)                                                            AS total_cost,
    ROUND(SUM(b.row_revenue) - SUM(b.row_cost), 2)                                         AS profit,
    ROUND(
        (SUM(b.row_revenue) - SUM(b.row_cost)) / NULLIF(SUM(b.row_revenue), 0) * 100, 2
    )                                                                                       AS margin_pct
FROM base b
INNER JOIN negative_lanes nl ON b.lane = nl.lane
GROUP BY b.lane, b.clientName
ORDER BY profit ASC;


-- ============================================================
-- REPORT 4: Data Quality Flags
-- ============================================================

-- 4a: Complete rows where revenue is NULL/0 but cost > 0
--     Indicates revenue not recorded for a delivered, costed shipment
SELECT
    orderCode,
    warpId,
    loadId,
    startMarket,
    endMarket,
    shipmentStatus,
    accessorialType,
    revenueAllocationNumber,
    costAllocationNumber
FROM otp_reports
WHERE shipmentStatus = 'Complete'
  AND (revenueAllocationNumber IS NULL OR revenueAllocationNumber = 0)
  AND costAllocationNumber > 0
  AND (equipment != 'Storage' OR equipment IS NULL)
  AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
ORDER BY costAllocationNumber DESC;


-- 4b: Lanes where margin_pct > 100% or < -100%
--     Extreme margins usually signal aggregation error or data entry issue
WITH base AS (
    SELECT
        CONCAT(startMarket, ' → ', endMarket)                                              AS lane,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(revenueAllocationNumber, 0)
            ELSE 0
        END AS row_revenue,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(costAllocationNumber, 0)
            ELSE 0
        END AS row_cost
    FROM otp_reports
    WHERE (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
      AND startMarket IS NOT NULL AND startMarket != ''
      AND endMarket   IS NOT NULL AND endMarket   != ''
      AND (equipment != 'Storage' OR equipment IS NULL)
      AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
),
lane_summary AS (
    SELECT
        lane,
        SUM(row_revenue)                                                                    AS total_revenue,
        SUM(row_cost)                                                                       AS total_cost,
        ROUND(SUM(row_revenue) - SUM(row_cost), 2)                                         AS profit,
        ROUND(
            (SUM(row_revenue) - SUM(row_cost)) / NULLIF(SUM(row_revenue), 0) * 100, 2
        )                                                                                   AS margin_pct
    FROM base
    GROUP BY lane
)
SELECT
    lane,
    total_revenue,
    total_cost,
    profit,
    margin_pct
FROM lane_summary
WHERE margin_pct > 100 OR margin_pct < -100
ORDER BY margin_pct ASC;


-- 4c: Complete, non-TONU rows where revenue > 0 but cost is NULL/0
--     Indicates missing carrier cost for a revenue-generating delivered shipment
SELECT
    orderCode,
    warpId,
    loadId,
    startMarket,
    endMarket,
    shipmentStatus,
    accessorialType,
    revenueAllocationNumber,
    costAllocationNumber
FROM otp_reports
WHERE shipmentStatus = 'Complete'
  AND (accessorialType IS NULL OR accessorialType != 'TONU')
  AND revenueAllocationNumber > 0
  AND (costAllocationNumber IS NULL OR costAllocationNumber = 0)
  AND (equipment != 'Storage' OR equipment IS NULL)
  AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
ORDER BY revenueAllocationNumber DESC;


-- 4d: Count of distinct loadIds in negative-margin lanes with missing carrierName in routes
--     Reveals how much of the carrier breakdown (R2) is blind due to missing route data
WITH base_lanes AS (
    SELECT
        loadId,
        CONCAT(startMarket, ' → ', endMarket)                                              AS lane,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(revenueAllocationNumber, 0)
            ELSE 0
        END AS row_revenue,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(costAllocationNumber, 0)
            ELSE 0
        END AS row_cost
    FROM otp_reports
    WHERE (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
      AND startMarket IS NOT NULL AND startMarket != ''
      AND endMarket   IS NOT NULL AND endMarket   != ''
      AND (equipment != 'Storage' OR equipment IS NULL)
      AND loadId IS NOT NULL AND loadId != ''
      AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
),
lane_profits AS (
    SELECT lane, SUM(row_revenue) - SUM(row_cost) AS profit
    FROM base_lanes
    GROUP BY lane
),
negative_lanes AS (
    SELECT lane FROM lane_profits WHERE profit < 0
),
negative_load_ids AS (
    SELECT DISTINCT loadId
    FROM base_lanes bl
    INNER JOIN negative_lanes nl ON bl.lane = nl.lane
)
SELECT
    COUNT(DISTINCT nli.loadId)                                                              AS total_loadids_in_neg_lanes,
    COUNT(DISTINCT CASE
        WHEN r.routeId IS NULL OR r.carrierName IS NULL OR r.carrierName = ''
        THEN nli.loadId
    END)                                                                                    AS loadids_missing_carrier,
    ROUND(
        COUNT(DISTINCT CASE
            WHEN r.routeId IS NULL OR r.carrierName IS NULL OR r.carrierName = ''
            THEN nli.loadId
        END) / NULLIF(COUNT(DISTINCT nli.loadId), 0) * 100, 1
    )                                                                                       AS pct_missing_carrier
FROM negative_load_ids nli
LEFT JOIN routes r ON nli.loadId = r.routeId;


-- ============================================================
-- REPORT 5: Month-over-Month Trend — Negative Lanes Only
--   Grouped by lane + calendar month
-- ============================================================
WITH base AS (
    SELECT
        CONCAT(startMarket, ' → ', endMarket)                                              AS lane,
        pickWindowFrom,
        mainShipment,
        shipmentStatus,
        accessorialType,
        pickLocationName,
        dropLocationName,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(revenueAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(revenueAllocationNumber, 0)
            ELSE 0
        END AS row_revenue,
        CASE
            WHEN accessorialType = 'TONU'                                                  THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'Complete'                                               THEN COALESCE(costAllocationNumber, 0)
            WHEN shipmentStatus = 'canceled' AND pickLocationName = dropLocationName       THEN COALESCE(costAllocationNumber, 0)
            ELSE 0
        END AS row_cost
    FROM otp_reports
    WHERE (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
      AND startMarket IS NOT NULL AND startMarket != ''
      AND endMarket   IS NOT NULL AND endMarket   != ''
      AND (equipment != 'Storage' OR equipment IS NULL)
      AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
),
lane_profits AS (
    SELECT lane, SUM(row_revenue) - SUM(row_cost) AS profit
    FROM base
    GROUP BY lane
),
negative_lanes AS (
    SELECT lane FROM lane_profits WHERE profit < 0
)
SELECT
    b.lane,
    DATE_FORMAT(STR_TO_DATE(b.pickWindowFrom, '%m/%d/%Y %H:%i:%s'), '%Y-%m')               AS month,
    COUNT(CASE WHEN b.mainShipment = 'YES' AND b.shipmentStatus = 'Complete' THEN 1 END)  AS shipment_count,
    ROUND(SUM(b.row_revenue), 2)                                                            AS total_revenue,
    ROUND(SUM(b.row_cost),    2)                                                            AS total_cost,
    ROUND(SUM(b.row_revenue) - SUM(b.row_cost), 2)                                         AS profit,
    ROUND(
        (SUM(b.row_revenue) - SUM(b.row_cost)) / NULLIF(SUM(b.row_revenue), 0) * 100, 2
    )                                                                                       AS margin_pct
FROM base b
INNER JOIN negative_lanes nl ON b.lane = nl.lane
GROUP BY b.lane, month
ORDER BY b.lane, month;


-- ============================================================
-- SANITY CHECK: 5–10 Order Codes from Extreme Lanes
--   Run AFTER Report 1. Replace the IN list with the top 3
--   most negative lanes and top 2 most positive lanes from R1.
--   Verify: revenue, cost, and profit per row make sense.
--   Confirm no double-counting (LTL YES vs NO rows on same orderCode).
-- ============================================================
SELECT
    orderCode,
    warpId,
    loadId,
    mainShipment,
    shipmentStatus,
    accessorialType,
    CONCAT(startMarket, ' → ', endMarket)                                                  AS lane,
    pickLocationName,
    dropLocationName,
    revenueAllocationNumber,
    costAllocationNumber,
    COALESCE(revenueAllocationNumber, 0) - COALESCE(costAllocationNumber, 0)               AS row_profit
FROM otp_reports
WHERE CONCAT(startMarket, ' → ', endMarket) IN (
    -- TODO: paste top 3 negative + top 2 positive lane names from Report 1 here
    -- e.g., 'LAX → EWR', 'ORD → ATL', 'DFW → LAX'
    'REPLACE_WITH_LANE_1',
    'REPLACE_WITH_LANE_2',
    'REPLACE_WITH_LANE_3'
)
  AND (shipmentStatus IN ('Complete', 'canceled') OR accessorialType = 'TONU')
  AND (equipment != 'Storage' OR equipment IS NULL)
  AND STR_TO_DATE(pickWindowFrom, '%m/%d/%Y %H:%i:%s') BETWEEN '2025-11-01' AND '2026-03-03'
ORDER BY orderCode, mainShipment DESC, warpId
LIMIT 100;
