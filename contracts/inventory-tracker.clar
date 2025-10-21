;; Inventory Tracker Contract
;; Track stock levels and product movement patterns for small businesses

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_INVALID_PARAMS (err u102))
(define-constant ERR_INSUFFICIENT_STOCK (err u103))
(define-constant ERR_ALREADY_EXISTS (err u104))
(define-constant ERR_INVALID_LOCATION (err u105))
(define-constant ERR_PRODUCT_INACTIVE (err u106))

;; Movement types
(define-constant MOVEMENT_PURCHASE u1)
(define-constant MOVEMENT_SALE u2)
(define-constant MOVEMENT_ADJUSTMENT u3)
(define-constant MOVEMENT_TRANSFER u4)
(define-constant MOVEMENT_RETURN u5)
(define-constant MOVEMENT_DAMAGE u6)

;; Product categories
(define-constant CATEGORY_GENERAL u1)
(define-constant CATEGORY_PERISHABLE u2)
(define-constant CATEGORY_ELECTRONICS u3)
(define-constant CATEGORY_CLOTHING u4)
(define-constant CATEGORY_FOOD u5)

;; Alert thresholds
(define-constant LOW_STOCK_THRESHOLD u10)
(define-constant CRITICAL_STOCK_THRESHOLD u5)

;; Data Variables
(define-data-var next-product-id uint u1)
(define-data-var next-location-id uint u1)
(define-data-var next-movement-id uint u1)
(define-data-var next-supplier-id uint u1)
(define-data-var total-products uint u0)
(define-data-var total-locations uint u0)

;; Product catalog structure
(define-map products
    uint
    {
        owner: principal,
        sku: (string-ascii 50),
        name: (string-ascii 200),
        description: (string-ascii 500),
        category: uint,
        unit-price: uint, ;; in micro-STX
        cost-price: uint, ;; in micro-STX
        supplier-id: uint,
        barcode: (optional (string-ascii 50)),
        weight: (optional uint), ;; in grams
        dimensions: (optional (string-ascii 50)), ;; "LxWxH in cm"
        is-active: bool,
        created-at: uint,
        updated-at: uint,
        min-stock-level: uint,
        max-stock-level: uint,
        reorder-point: uint,
        reorder-quantity: uint
    }
)

;; Stock levels by location and product
(define-map stock-levels
    { product-id: uint, location-id: uint }
    {
        current-stock: uint,
        reserved-stock: uint,
        available-stock: uint,
        last-counted: uint,
        last-movement: uint,
        average-daily-usage: uint,
        days-of-supply: uint,
        reorder-needed: bool
    }
)

;; Location/warehouse information
(define-map locations
    uint
    {
        owner: principal,
        name: (string-ascii 100),
        address: (string-ascii 300),
        location-type: (string-ascii 50), ;; "store", "warehouse", "supplier"
        is-active: bool,
        created-at: uint,
        manager: (optional principal)
    }
)

;; Inventory movements/transactions
(define-map inventory-movements
    uint
    {
        product-id: uint,
        location-id: uint,
        movement-type: uint,
        quantity: uint,
        unit-price: uint,
        total-value: uint,
        from-location: (optional uint),
        to-location: (optional uint),
        reference-number: (optional (string-ascii 50)),
        notes: (optional (string-ascii 300)),
        created-by: principal,
        created-at: uint,
        batch-number: (optional (string-ascii 50)),
        expiry-date: (optional uint)
    }
)

;; Supplier information
(define-map suppliers
    uint
    {
        owner: principal,
        name: (string-ascii 200),
        contact-person: (string-ascii 100),
        phone: (string-ascii 20),
        email: (string-ascii 100),
        address: (string-ascii 300),
        payment-terms: (string-ascii 100),
        lead-time-days: uint,
        is-active: bool,
        rating: uint, ;; 1-5 scale
        created-at: uint
    }
)

;; Product movement history for analytics
(define-map product-movement-history
    uint ;; product-id
    (list 100 uint) ;; movement-ids
)

;; Low stock alerts
(define-map stock-alerts
    { product-id: uint, location-id: uint }
    {
        alert-type: (string-ascii 20), ;; "low", "critical", "overstock"
        threshold: uint,
        current-level: uint,
        created-at: uint,
        acknowledged: bool,
        acknowledged-by: (optional principal)
    }
)

;; Daily stock summaries for reporting
(define-map daily-stock-summary
    { date: uint, location-id: uint }
    {
        total-products: uint,
        total-value: uint,
        movements-count: uint,
        low-stock-items: uint,
        out-of-stock-items: uint,
        reorder-needed: uint
    }
)

;; Private Functions

;; Calculate available stock (current - reserved)
(define-private (calculate-available-stock (current uint) (reserved uint))
    (if (>= current reserved)
        (- current reserved)
        u0
    )
)

;; Update stock levels after movement
(define-private (update-stock-levels (product-id uint) (location-id uint) (quantity-change int) (movement-type uint))
    (let 
        (
            (stock-key { product-id: product-id, location-id: location-id })
            (current-stock (default-to {
                current-stock: u0,
                reserved-stock: u0,
                available-stock: u0,
                last-counted: u0,
                last-movement: u0,
                average-daily-usage: u0,
                days-of-supply: u0,
                reorder-needed: false
            } (map-get? stock-levels stock-key)))
            (new-current (if (< quantity-change 0)
                           (if (>= (get current-stock current-stock) (to-uint (- 0 quantity-change)))
                               (- (get current-stock current-stock) (to-uint (- 0 quantity-change)))
                               u0)
                           (+ (get current-stock current-stock) (to-uint quantity-change))))
            (new-available (calculate-available-stock new-current (get reserved-stock current-stock)))
            (product-info (unwrap-panic (map-get? products product-id)))
            (needs-reorder (< new-current (get reorder-point product-info)))
        )
        (map-set stock-levels stock-key {
            current-stock: new-current,
            reserved-stock: (get reserved-stock current-stock),
            available-stock: new-available,
            last-counted: (get last-counted current-stock),
            last-movement: stacks-block-height,
            average-daily-usage: (get average-daily-usage current-stock),
            days-of-supply: (if (> (get average-daily-usage current-stock) u0)
                             (/ new-current (get average-daily-usage current-stock))
                             u999),
            reorder-needed: needs-reorder
        })
        
        ;; Create stock alert if needed
        (if (or (< new-current LOW_STOCK_THRESHOLD) needs-reorder)
            (create-stock-alert product-id location-id new-current)
            true
        )
    )
)

;; Create stock alert
(define-private (create-stock-alert (product-id uint) (location-id uint) (current-level uint))
    (let 
        (
            (alert-key { product-id: product-id, location-id: location-id })
            (alert-type (if (< current-level CRITICAL_STOCK_THRESHOLD) "critical" "low"))
        )
        (map-set stock-alerts alert-key {
            alert-type: alert-type,
            threshold: (if (< current-level CRITICAL_STOCK_THRESHOLD) CRITICAL_STOCK_THRESHOLD LOW_STOCK_THRESHOLD),
            current-level: current-level,
            created-at: stacks-block-height,
            acknowledged: false,
            acknowledged-by: none
        })
    )
)

;; Add movement to product history
(define-private (add-to-movement-history (product-id uint) (movement-id uint))
    (let 
        (
            (current-history (default-to (list) (map-get? product-movement-history product-id)))
        )
        (map-set product-movement-history product-id
            (unwrap-panic (as-max-len? (append current-history movement-id) u100))
        )
    )
)

;; Public Functions

;; Add a new product to the catalog
(define-public (add-product
    (sku (string-ascii 50))
    (name (string-ascii 200))
    (description (string-ascii 500))
    (category uint)
    (unit-price uint)
    (cost-price uint)
    (supplier-id uint)
    (barcode (optional (string-ascii 50)))
    (weight (optional uint))
    (dimensions (optional (string-ascii 50)))
    (min-stock-level uint)
    (max-stock-level uint)
    (reorder-point uint)
    (reorder-quantity uint)
)
    (let 
        (
            (product-id (var-get next-product-id))
        )
        (asserts! (> (len sku) u0) ERR_INVALID_PARAMS)
        (asserts! (> (len name) u0) ERR_INVALID_PARAMS)
        (asserts! (and (>= category u1) (<= category u5)) ERR_INVALID_PARAMS)
        (asserts! (> unit-price u0) ERR_INVALID_PARAMS)
        (asserts! (> reorder-quantity u0) ERR_INVALID_PARAMS)
        
        (map-set products product-id {
            owner: tx-sender,
            sku: sku,
            name: name,
            description: description,
            category: category,
            unit-price: unit-price,
            cost-price: cost-price,
            supplier-id: supplier-id,
            barcode: barcode,
            weight: weight,
            dimensions: dimensions,
            is-active: true,
            created-at: stacks-block-height,
            updated-at: stacks-block-height,
            min-stock-level: min-stock-level,
            max-stock-level: max-stock-level,
            reorder-point: reorder-point,
            reorder-quantity: reorder-quantity
        })
        
        (var-set next-product-id (+ product-id u1))
        (var-set total-products (+ (var-get total-products) u1))
        
        (ok product-id)
    )
)

;; Add a new location/warehouse
(define-public (add-location
    (name (string-ascii 100))
    (address (string-ascii 300))
    (location-type (string-ascii 50))
    (manager (optional principal))
)
    (let 
        (
            (location-id (var-get next-location-id))
        )
        (asserts! (> (len name) u0) ERR_INVALID_PARAMS)
        (asserts! (> (len address) u0) ERR_INVALID_PARAMS)
        
        (map-set locations location-id {
            owner: tx-sender,
            name: name,
            address: address,
            location-type: location-type,
            is-active: true,
            created-at: stacks-block-height,
            manager: manager
        })
        
        (var-set next-location-id (+ location-id u1))
        (var-set total-locations (+ (var-get total-locations) u1))
        
        (ok location-id)
    )
)

;; Record inventory movement
(define-public (record-movement
    (product-id uint)
    (location-id uint)
    (movement-type uint)
    (quantity uint)
    (unit-price uint)
    (from-location (optional uint))
    (to-location (optional uint))
    (reference-number (optional (string-ascii 50)))
    (notes (optional (string-ascii 300)))
    (batch-number (optional (string-ascii 50)))
    (expiry-date (optional uint))
)
    (let 
        (
            (movement-id (var-get next-movement-id))
            (product (unwrap! (map-get? products product-id) ERR_NOT_FOUND))
            (location (unwrap! (map-get? locations location-id) ERR_NOT_FOUND))
            (total-value (* quantity unit-price))
            (quantity-change (if (or (is-eq movement-type MOVEMENT_PURCHASE)
                                    (is-eq movement-type MOVEMENT_RETURN)
                                    (is-eq movement-type MOVEMENT_ADJUSTMENT))
                               (to-int quantity)
                               (to-int (- u0 quantity))))
        )
        (asserts! (and (>= movement-type u1) (<= movement-type u6)) ERR_INVALID_PARAMS)
        (asserts! (> quantity u0) ERR_INVALID_PARAMS)
        (asserts! (get is-active product) ERR_PRODUCT_INACTIVE)
        (asserts! (get is-active location) ERR_INVALID_LOCATION)
        
        ;; For sales and transfers, check if enough stock is available
        (if (or (is-eq movement-type MOVEMENT_SALE)
                (is-eq movement-type MOVEMENT_TRANSFER)
                (is-eq movement-type MOVEMENT_DAMAGE))
            (let 
                (
                    (current-stock (get current-stock 
                        (default-to { current-stock: u0, reserved-stock: u0, available-stock: u0, 
                                     last-counted: u0, last-movement: u0, average-daily-usage: u0, 
                                     days-of-supply: u0, reorder-needed: false }
                                   (map-get? stock-levels { product-id: product-id, location-id: location-id }))))
                )
                (asserts! (>= current-stock quantity) ERR_INSUFFICIENT_STOCK)
            )
            true
        )
        
        ;; Record the movement
        (map-set inventory-movements movement-id {
            product-id: product-id,
            location-id: location-id,
            movement-type: movement-type,
            quantity: quantity,
            unit-price: unit-price,
            total-value: total-value,
            from-location: from-location,
            to-location: to-location,
            reference-number: reference-number,
            notes: notes,
            created-by: tx-sender,
            created-at: stacks-block-height,
            batch-number: batch-number,
            expiry-date: expiry-date
        })
        
        ;; Update stock levels
        (update-stock-levels product-id location-id quantity-change movement-type)
        
        ;; Add to movement history
        (add-to-movement-history product-id movement-id)
        
        (var-set next-movement-id (+ movement-id u1))
        
        (ok movement-id)
    )
)

;; Add supplier information
(define-public (add-supplier
    (name (string-ascii 200))
    (contact-person (string-ascii 100))
    (phone (string-ascii 20))
    (email (string-ascii 100))
    (address (string-ascii 300))
    (payment-terms (string-ascii 100))
    (lead-time-days uint)
)
    (let 
        (
            (supplier-id (var-get next-supplier-id))
        )
        (asserts! (> (len name) u0) ERR_INVALID_PARAMS)
        (asserts! (> (len contact-person) u0) ERR_INVALID_PARAMS)
        
        (map-set suppliers supplier-id {
            owner: tx-sender,
            name: name,
            contact-person: contact-person,
            phone: phone,
            email: email,
            address: address,
            payment-terms: payment-terms,
            lead-time-days: lead-time-days,
            is-active: true,
            rating: u3, ;; Default rating
            created-at: stacks-block-height
        })
        
        (var-set next-supplier-id (+ supplier-id u1))
        
        (ok supplier-id)
    )
)

;; Acknowledge stock alert
(define-public (acknowledge-alert (product-id uint) (location-id uint))
    (let 
        (
            (alert-key { product-id: product-id, location-id: location-id })
            (alert (unwrap! (map-get? stock-alerts alert-key) ERR_NOT_FOUND))
        )
        (map-set stock-alerts alert-key 
            (merge alert {
                acknowledged: true,
                acknowledged-by: (some tx-sender)
            })
        )
        
        (ok true)
    )
)

;; Update product pricing
(define-public (update-product-pricing (product-id uint) (unit-price uint) (cost-price uint))
    (let 
        (
            (product (unwrap! (map-get? products product-id) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender (get owner product)) ERR_UNAUTHORIZED)
        (asserts! (> unit-price u0) ERR_INVALID_PARAMS)
        
        (map-set products product-id 
            (merge product {
                unit-price: unit-price,
                cost-price: cost-price,
                updated-at: stacks-block-height
            })
        )
        
        (ok true)
    )
)

;; Read-Only Functions

;; Get product information
(define-read-only (get-product (product-id uint))
    (map-get? products product-id)
)

;; Get stock levels for a product at a location
(define-read-only (get-stock-level (product-id uint) (location-id uint))
    (map-get? stock-levels { product-id: product-id, location-id: location-id })
)

;; Get location information
(define-read-only (get-location (location-id uint))
    (map-get? locations location-id)
)

;; Get inventory movement details
(define-read-only (get-movement (movement-id uint))
    (map-get? inventory-movements movement-id)
)

;; Get supplier information
(define-read-only (get-supplier (supplier-id uint))
    (map-get? suppliers supplier-id)
)

;; Get product movement history
(define-read-only (get-product-history (product-id uint))
    (map-get? product-movement-history product-id)
)

;; Get stock alert for a product/location
(define-read-only (get-stock-alert (product-id uint) (location-id uint))
    (map-get? stock-alerts { product-id: product-id, location-id: location-id })
)

;; Get daily stock summary
(define-read-only (get-daily-summary (date uint) (location-id uint))
    (map-get? daily-stock-summary { date: date, location-id: location-id })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
    {
        total-products: (var-get total-products),
        total-locations: (var-get total-locations),
        next-product-id: (var-get next-product-id),
        next-movement-id: (var-get next-movement-id),
        next-supplier-id: (var-get next-supplier-id)
    }
)
