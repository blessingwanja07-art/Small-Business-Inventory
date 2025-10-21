;; Demand Forecaster Contract
;; Predict future demand and optimal reorder points for inventory management

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_NOT_FOUND (err u201))
(define-constant ERR_INVALID_PARAMS (err u202))
(define-constant ERR_INSUFFICIENT_DATA (err u203))
(define-constant ERR_ALREADY_EXISTS (err u204))
(define-constant ERR_INVALID_PERIOD (err u205))

;; Forecasting parameters
(define-constant MIN_HISTORY_DAYS u30) ;; Minimum days of data needed for forecasting
(define-constant MAX_FORECAST_DAYS u365) ;; Maximum forecast horizon
(define-constant SEASONAL_CYCLE_DAYS u365) ;; Days in a seasonal cycle
(define-constant TREND_WEIGHT u70) ;; Weight for trend component (out of 100)
(define-constant SEASONAL_WEIGHT u20) ;; Weight for seasonal component
(define-constant NOISE_WEIGHT u10) ;; Weight for random variation

;; Forecasting models
(define-constant MODEL_SIMPLE_AVERAGE u1)
(define-constant MODEL_WEIGHTED_AVERAGE u2)
(define-constant MODEL_EXPONENTIAL_SMOOTHING u3)
(define-constant MODEL_SEASONAL_TREND u4)

;; Data Variables
(define-data-var next-forecast-id uint u1)
(define-data-var next-sales-record-id uint u1)
(define-data-var total-forecasts uint u0)
(define-data-var last-forecast-update uint u0)

;; Historical sales data
(define-map sales-history
    uint ;; sales-record-id
    {
        product-id: uint,
        location-id: uint,
        date: uint, ;; block-height as date proxy
        quantity-sold: uint,
        revenue: uint,
        day-of-week: uint, ;; 1-7
        week-of-year: uint, ;; 1-52
        month-of-year: uint, ;; 1-12
        is-holiday: bool,
        is-promotion: bool,
        weather-factor: uint, ;; 1-5 scale (1=very bad, 5=perfect)
        recorded-by: principal,
        created-at: uint
    }
)

;; Demand forecasts
(define-map demand-forecasts
    uint ;; forecast-id
    {
        product-id: uint,
        location-id: uint,
        forecast-date: uint,
        forecast-horizon-days: uint,
        predicted-demand: uint,
        confidence-level: uint, ;; 1-100 percentage
        model-used: uint,
        trend-component: uint,
        seasonal-component: uint,
        base-demand: uint,
        forecast-accuracy: (optional uint), ;; Filled after actual results
        created-at: uint,
        created-by: principal,
        is-active: bool
    }
)

;; Reorder recommendations
(define-map reorder-recommendations
    { product-id: uint, location-id: uint }
    {
        recommended-quantity: uint,
        optimal-reorder-point: uint,
        safety-stock-level: uint,
        expected-demand: uint,
        lead-time-demand: uint,
        service-level: uint, ;; 90, 95, 99 etc.
        cost-per-stockout: uint,
        holding-cost-per-unit: uint,
        last-updated: uint,
        confidence-score: uint,
        urgency-level: uint ;; 1-5 scale
    }
)

;; Seasonal patterns
(define-map seasonal-patterns
    { product-id: uint, period-type: (string-ascii 20) } ;; "weekly", "monthly", "yearly"
    {
        pattern-data: (list 12 uint), ;; Seasonal multipliers
        strength: uint, ;; How strong the seasonal pattern is (1-100)
        last-calculated: uint,
        sample-size: uint,
        pattern-stability: uint ;; How consistent the pattern is
    }
)

;; Market trends
(define-map market-trends
    uint ;; product-id
    {
        trend-direction: (string-ascii 10), ;; "up", "down", "stable"
        trend-strength: uint, ;; 1-100
        growth-rate: int, ;; percentage change per period
        trend-duration: uint, ;; periods the trend has been active
        trend-confidence: uint, ;; 1-100
        last-updated: uint,
        inflection-points: (list 10 uint) ;; Block heights where trend changed
    }
)

;; Product sales aggregates for quick lookup
(define-map product-sales-summary
    { product-id: uint, location-id: uint, period: uint } ;; period = week number
    {
        total-quantity: uint,
        total-revenue: uint,
        average-daily-sales: uint,
        peak-day-sales: uint,
        sales-variance: uint,
        number-of-sales: uint,
        last-sale-date: uint
    }
)

;; Forecast accuracy tracking
(define-map forecast-accuracy
    uint ;; product-id
    {
        total-forecasts: uint,
        accurate-forecasts: uint, ;; Within 10% of actual
        average-error: uint, ;; Average percentage error
        rmse: uint, ;; Root mean square error
        bias: int, ;; Systematic over/under forecasting
        last-accuracy-check: uint,
        model-performance: (list 4 uint) ;; Accuracy of each model type
    }
)

;; Private Functions

;; Calculate simple moving average
(define-private (calculate-simple-average (sales-data (list 30 uint)))
    (let 
        (
            (sum (fold + sales-data u0))
            (count (len sales-data))
        )
        (if (> count u0)
            (/ sum count)
            u0
        )
    )
)

;; Calculate weighted moving average (recent data has more weight)
(define-private (calculate-weighted-average (sales-data (list 30 uint)))
    (let 
        (
            (weights (list u30 u29 u28 u27 u26 u25 u24 u23 u22 u21 u20 u19 u18 u17 u16 u15 u14 u13 u12 u11 u10 u9 u8 u7 u6 u5 u4 u3 u2 u1))
            (weighted-sum (fold + (map * sales-data weights) u0))
            (weight-sum (fold + weights u0))
        )
        (if (> weight-sum u0)
            (/ weighted-sum weight-sum)
            u0
        )
    )
)

;; Apply exponential smoothing
(define-private (apply-exponential-smoothing (current-value uint) (previous-forecast uint) (alpha uint))
    (let 
        (
            (alpha-decimal (/ alpha u100)) ;; Convert percentage to decimal-like
            (weighted-current (* current-value alpha-decimal))
            (weighted-previous (* previous-forecast (- u100 alpha-decimal)))
        )
        (/ (+ weighted-current weighted-previous) u100)
    )
)

;; Calculate seasonal index
(define-private (calculate-seasonal-index (period-sales (list 12 uint)) (average-sales uint))
    (if (> average-sales u0)
        period-sales ;; Simplified - would normally calculate seasonal indices
        (list u100 u100 u100 u100 u100 u100 u100 u100 u100 u100 u100 u100)
    )
)

;; Determine optimal reorder point
(define-private (calculate-optimal-reorder-point (avg-demand uint) (lead-time uint) (service-level uint))
    (let 
        (
            (lead-time-demand (* avg-demand lead-time))
            (safety-multiplier (if (>= service-level u99) u3
                               (if (>= service-level u95) u2
                               (if (>= service-level u90) u1 u0))))
            (safety-stock (* avg-demand safety-multiplier))
        )
        (+ lead-time-demand safety-stock)
    )
)

;; Calculate forecast confidence based on data quality
(define-private (calculate-confidence (data-points uint) (variance uint) (trend-stability uint))
    (let 
        (
            (data-score (if (>= data-points u90) u40
                        (if (>= data-points u60) u30
                        (if (>= data-points u30) u20 u10))))
            (variance-score (if (<= variance u10) u30
                           (if (<= variance u25) u20
                           (if (<= variance u50) u10 u5))))
            (stability-score (if (>= trend-stability u80) u30
                            (if (>= trend-stability u60) u20
                            (if (>= trend-stability u40) u10 u5))))
        )
        (+ data-score variance-score stability-score)
    )
)

;; Public Functions

;; Record sales data for forecasting
(define-public (record-sales-data
    (product-id uint)
    (location-id uint)
    (date uint)
    (quantity-sold uint)
    (revenue uint)
    (day-of-week uint)
    (week-of-year uint)
    (month-of-year uint)
    (is-holiday bool)
    (is-promotion bool)
    (weather-factor uint)
)
    (let 
        (
            (sales-record-id (var-get next-sales-record-id))
        )
        (asserts! (and (>= day-of-week u1) (<= day-of-week u7)) ERR_INVALID_PARAMS)
        (asserts! (and (>= week-of-year u1) (<= week-of-year u52)) ERR_INVALID_PARAMS)
        (asserts! (and (>= month-of-year u1) (<= month-of-year u12)) ERR_INVALID_PARAMS)
        (asserts! (and (>= weather-factor u1) (<= weather-factor u5)) ERR_INVALID_PARAMS)
        (asserts! (> quantity-sold u0) ERR_INVALID_PARAMS)
        
        (map-set sales-history sales-record-id {
            product-id: product-id,
            location-id: location-id,
            date: date,
            quantity-sold: quantity-sold,
            revenue: revenue,
            day-of-week: day-of-week,
            week-of-year: week-of-year,
            month-of-year: month-of-year,
            is-holiday: is-holiday,
            is-promotion: is-promotion,
            weather-factor: weather-factor,
            recorded-by: tx-sender,
            created-at: stacks-block-height
        })
        
        ;; Update sales summary for the period
        (update-sales-summary product-id location-id week-of-year quantity-sold revenue)
        
        (var-set next-sales-record-id (+ sales-record-id u1))
        
        (ok sales-record-id)
    )
)

;; Update sales summary for aggregated data
(define-private (update-sales-summary (product-id uint) (location-id uint) (period uint) (quantity uint) (revenue uint))
    (let 
        (
            (summary-key { product-id: product-id, location-id: location-id, period: period })
            (current-summary (default-to {
                total-quantity: u0,
                total-revenue: u0,
                average-daily-sales: u0,
                peak-day-sales: u0,
                sales-variance: u0,
                number-of-sales: u0,
                last-sale-date: u0
            } (map-get? product-sales-summary summary-key)))
            (new-quantity (+ (get total-quantity current-summary) quantity))
            (new-revenue (+ (get total-revenue current-summary) revenue))
            (new-count (+ (get number-of-sales current-summary) u1))
            (new-average (if (> new-count u0) (/ new-quantity new-count) u0))
        )
        (map-set product-sales-summary summary-key {
            total-quantity: new-quantity,
            total-revenue: new-revenue,
            average-daily-sales: new-average,
            peak-day-sales: (if (> quantity (get peak-day-sales current-summary)) quantity (get peak-day-sales current-summary)),
            sales-variance: (get sales-variance current-summary), ;; Would need more complex calculation
            number-of-sales: new-count,
            last-sale-date: stacks-block-height
        })
    )
)

;; Generate demand forecast
(define-public (generate-forecast
    (product-id uint)
    (location-id uint)
    (forecast-horizon-days uint)
    (model-type uint)
    (service-level uint)
)
    (let 
        (
            (forecast-id (var-get next-forecast-id))
            ;; Get historical data for the product/location
            (summary-data (default-to {
                total-quantity: u0,
                total-revenue: u0,
                average-daily-sales: u0,
                peak-day-sales: u0,
                sales-variance: u0,
                number-of-sales: u0,
                last-sale-date: u0
            } (map-get? product-sales-summary { product-id: product-id, location-id: location-id, period: u1 })))
            (base-demand (get average-daily-sales summary-data))
            ;; Apply forecasting model
            (predicted-demand (apply-forecasting-model base-demand model-type forecast-horizon-days))
            (confidence (calculate-confidence (get number-of-sales summary-data) 
                                            (get sales-variance summary-data) 
                                            u75)) ;; Assume 75% trend stability
        )
        (asserts! (and (>= model-type u1) (<= model-type u4)) ERR_INVALID_PARAMS)
        (asserts! (and (<= forecast-horizon-days MAX_FORECAST_DAYS) (> forecast-horizon-days u0)) ERR_INVALID_PERIOD)
        (asserts! (and (>= service-level u80) (<= service-level u99)) ERR_INVALID_PARAMS)
        (asserts! (>= (get number-of-sales summary-data) u10) ERR_INSUFFICIENT_DATA)
        
        ;; Create forecast record
        (map-set demand-forecasts forecast-id {
            product-id: product-id,
            location-id: location-id,
            forecast-date: stacks-block-height,
            forecast-horizon-days: forecast-horizon-days,
            predicted-demand: predicted-demand,
            confidence-level: confidence,
            model-used: model-type,
            trend-component: (/ predicted-demand u4), ;; Simplified trend component
            seasonal-component: (/ predicted-demand u5), ;; Simplified seasonal component
            base-demand: base-demand,
            forecast-accuracy: none,
            created-at: stacks-block-height,
            created-by: tx-sender,
            is-active: true
        })
        
        ;; Generate reorder recommendation
        (generate-reorder-recommendation product-id location-id predicted-demand service-level)
        
        (var-set next-forecast-id (+ forecast-id u1))
        (var-set total-forecasts (+ (var-get total-forecasts) u1))
        (var-set last-forecast-update stacks-block-height)
        
        (ok forecast-id)
    )
)

;; Apply forecasting model based on type
(define-private (apply-forecasting-model (base-demand uint) (model-type uint) (horizon uint))
    (if (is-eq model-type MODEL_SIMPLE_AVERAGE)
        (* base-demand horizon)
        (if (is-eq model-type MODEL_WEIGHTED_AVERAGE)
            (* base-demand horizon) ;; Simplified - would weight recent data more
            (if (is-eq model-type MODEL_EXPONENTIAL_SMOOTHING)
                (apply-exponential-smoothing base-demand base-demand u30) ;; 30% smoothing factor
                (* base-demand horizon) ;; Default case
            )
        )
    )
)

;; Generate reorder recommendation
(define-private (generate-reorder-recommendation (product-id uint) (location-id uint) (expected-demand uint) (service-level uint))
    (let 
        (
            (lead-time u7) ;; Assume 7 days lead time
            (optimal-reorder-point (calculate-optimal-reorder-point expected-demand lead-time service-level))
            (safety-stock (/ expected-demand u5)) ;; 20% safety stock
            (recommended-qty (+ expected-demand safety-stock))
        )
        (map-set reorder-recommendations { product-id: product-id, location-id: location-id } {
            recommended-quantity: recommended-qty,
            optimal-reorder-point: optimal-reorder-point,
            safety-stock-level: safety-stock,
            expected-demand: expected-demand,
            lead-time-demand: (* expected-demand lead-time),
            service-level: service-level,
            cost-per-stockout: u1000, ;; Default cost
            holding-cost-per-unit: u10, ;; Default holding cost
            last-updated: stacks-block-height,
            confidence-score: u75, ;; Default confidence
            urgency-level: (if (< expected-demand u5) u5 u3) ;; High urgency for low stock
        })
    )
)

;; Update forecast accuracy after actual results are known
(define-public (update-forecast-accuracy (forecast-id uint) (actual-demand uint))
    (let 
        (
            (forecast (unwrap! (map-get? demand-forecasts forecast-id) ERR_NOT_FOUND))
            (predicted (get predicted-demand forecast))
            (error (if (> actual-demand predicted)
                      (- actual-demand predicted)
                      (- predicted actual-demand)))
            (accuracy-percent (if (> predicted u0)
                                (- u100 (/ (* error u100) predicted))
                                u0))
        )
        (asserts! (is-eq tx-sender (get created-by forecast)) ERR_UNAUTHORIZED)
        
        ;; Update forecast record
        (map-set demand-forecasts forecast-id 
            (merge forecast { forecast-accuracy: (some accuracy-percent) })
        )
        
        ;; Update overall accuracy tracking
        (update-accuracy-metrics (get product-id forecast) accuracy-percent error)
        
        (ok accuracy-percent)
    )
)

;; Update accuracy metrics for a product
(define-private (update-accuracy-metrics (product-id uint) (accuracy uint) (error uint))
    (let 
        (
            (current-accuracy (default-to {
                total-forecasts: u0,
                accurate-forecasts: u0,
                average-error: u0,
                rmse: u0,
                bias: 0,
                last-accuracy-check: u0,
                model-performance: (list u0 u0 u0 u0)
            } (map-get? forecast-accuracy product-id)))
            (total (+ (get total-forecasts current-accuracy) u1))
            (accurate (+ (get accurate-forecasts current-accuracy) (if (>= accuracy u90) u1 u0)))
            (new-avg-error (/ (+ (* (get average-error current-accuracy) (get total-forecasts current-accuracy)) error) total))
        )
        (map-set forecast-accuracy product-id {
            total-forecasts: total,
            accurate-forecasts: accurate,
            average-error: new-avg-error,
            rmse: (get rmse current-accuracy), ;; Would need more complex calculation
            bias: (get bias current-accuracy), ;; Would track systematic over/under prediction
            last-accuracy-check: stacks-block-height,
            model-performance: (get model-performance current-accuracy)
        })
    )
)

;; Calculate seasonal patterns
(define-public (calculate-seasonal-pattern (product-id uint) (period-type (string-ascii 20)))
    (let 
        (
            ;; This would analyze historical data to identify seasonal patterns
            ;; For now, using simplified approach
            (pattern-strength u60) ;; Assume moderate seasonality
            (default-pattern (list u80 u85 u95 u100 u105 u110 u100 u95 u90 u85 u80 u75))
        )
        (map-set seasonal-patterns { product-id: product-id, period-type: period-type } {
            pattern-data: default-pattern,
            strength: pattern-strength,
            last-calculated: stacks-block-height,
            sample-size: u52, ;; Assume 52 weeks of data
            pattern-stability: u70
        })
        
        (ok true)
    )
)

;; Read-Only Functions

;; Get sales history record
(define-read-only (get-sales-record (record-id uint))
    (map-get? sales-history record-id)
)

;; Get demand forecast
(define-read-only (get-forecast (forecast-id uint))
    (map-get? demand-forecasts forecast-id)
)

;; Get reorder recommendation
(define-read-only (get-reorder-recommendation (product-id uint) (location-id uint))
    (map-get? reorder-recommendations { product-id: product-id, location-id: location-id })
)

;; Get seasonal pattern
(define-read-only (get-seasonal-pattern (product-id uint) (period-type (string-ascii 20)))
    (map-get? seasonal-patterns { product-id: product-id, period-type: period-type })
)

;; Get sales summary
(define-read-only (get-sales-summary (product-id uint) (location-id uint) (period uint))
    (map-get? product-sales-summary { product-id: product-id, location-id: location-id, period: period })
)

;; Get forecast accuracy metrics
(define-read-only (get-accuracy-metrics (product-id uint))
    (map-get? forecast-accuracy product-id)
)

;; Get market trend
(define-read-only (get-market-trend (product-id uint))
    (map-get? market-trends product-id)
)

;; Get contract statistics
(define-read-only (get-forecaster-stats)
    {
        total-forecasts: (var-get total-forecasts),
        last-update: (var-get last-forecast-update),
        next-forecast-id: (var-get next-forecast-id),
        next-sales-record-id: (var-get next-sales-record-id)
    }
)
