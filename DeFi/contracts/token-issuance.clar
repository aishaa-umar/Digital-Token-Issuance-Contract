;; Digital Token Issuance Contract
;; A robust contract for creating and managing digital tokens with collateral backing

;; Constants
(define-constant ADMIN_ADDRESS tx-sender)
(define-constant ERROR_NOT_AUTHORIZED (err u100))
(define-constant ERROR_COLLATERAL_TOO_LOW (err u101))
(define-constant ERROR_HOLDING_NOT_FOUND (err u102))
(define-constant ERROR_INVALID_VALUE (err u103))
(define-constant ERROR_LIQUIDATION_LIMIT (err u104))
(define-constant ERROR_PRICE_FEED_FAILURE (err u105))
(define-constant ERROR_TOKEN_NOT_FOUND (err u106))
;; Added new error constants for input validation
(define-constant ERROR_INVALID_PARAMETER (err u107))
(define-constant ERROR_EMPTY_TEXT (err u108))

;; Minimum collateral ratio (150%)
(define-constant MINIMUM_COLLATERAL_RATIO u150)
(define-constant LIQUIDATION_COLLATERAL_RATIO u120)
(define-constant CALCULATION_PRECISION u100)

;; Data Variables
(define-data-var system-frozen bool false)
(define-data-var aggregate-token-supply uint u0)
(define-data-var liquidation-fee uint u10) ;; 10%

;; Data Maps
(define-map digital-tokens 
  { token-id: uint }
  { 
    name: (string-ascii 32),
    symbol: (string-ascii 10),
    price: uint,
    total-supply: uint,
    active: bool
  }
)

(define-map account-holdings
  { user: principal, token-id: uint }
  {
    collateral-amount: uint,
    synthetic-amount: uint,
    last-update: uint
  }
)

(define-map token-ownership
  { user: principal, token-id: uint }
  { balance: uint }
)

(define-map verified-price-feeds principal bool)
(define-map token-id-tracker uint uint)

;; Initialize token counter
(map-set token-id-tracker u0 u0)

;; Read-only functions
(define-read-only (get-token-details (token-id uint))
  (map-get? digital-tokens { token-id: token-id })
)

(define-read-only (get-account-holding (user principal) (token-id uint))
  (map-get? account-holdings { user: user, token-id: token-id })
)

(define-read-only (get-user-balance (user principal) (token-id uint))
  (default-to u0 (get balance (map-get? token-ownership { user: user, token-id: token-id })))
)

(define-read-only (compute-collateral-ratio (collateral uint) (synthetic uint) (price uint))
  (if (is-eq synthetic u0)
    u0
    (/ (* collateral CALCULATION_PRECISION) (* synthetic price))
  )
)

(define-read-only (check-liquidation-eligibility (user principal) (token-id uint))
  (match (get-account-holding user token-id)
    holding
    (match (get-token-details token-id)
      token-info
      (let ((current-ratio (compute-collateral-ratio 
                     (get collateral-amount holding)
                     (get synthetic-amount holding)
                     (get price token-info))))
        (< current-ratio LIQUIDATION_COLLATERAL_RATIO))
      false)
    false)
)

(define-read-only (get-system-metrics)
  {
    total-supply: (var-get aggregate-token-supply),
    paused: (var-get system-frozen),
    liquidation-penalty: (var-get liquidation-fee)
  }
)

;; Private functions
(define-private (verify-price-feed (oracle principal))
  (default-to false (map-get? verified-price-feeds oracle))
)

(define-private (set-token-balance (user principal) (token-id uint) (amount uint))
  (map-set token-ownership 
    { user: user, token-id: token-id }
    { balance: amount }
  )
)

;; Added input validation helper functions
(define-private (validate-text (str (string-ascii 32)))
  (> (len str) u0)
)

(define-private (validate-ticker (str (string-ascii 10)))
  (> (len str) u0)
)

(define-private (validate-address (addr principal))
  (not (is-eq addr 'SP000000000000000000002Q6VF78))
)

(define-private (token-registered (token-id uint))
  (is-some (map-get? digital-tokens { token-id: token-id }))
)

;; Public functions
(define-public (register-digital-token (name (string-ascii 32)) (symbol (string-ascii 10)) (initial-price uint))
  (let ((next-id (+ (default-to u0 (map-get? token-id-tracker u0)) u1)))
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (> initial-price u0) ERROR_INVALID_VALUE)
    ;; Added input validation for name and symbol
    (asserts! (validate-text name) ERROR_EMPTY_TEXT)
    (asserts! (validate-ticker symbol) ERROR_EMPTY_TEXT)
    
    (map-set digital-tokens
      { token-id: next-id }
      {
        name: name,
        symbol: symbol,
        price: initial-price,
        total-supply: u0,
        active: true
      }
    )
    (map-set token-id-tracker u0 next-id)
    (ok next-id)
  )
)

(define-public (authorize-price-feed (oracle principal))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    ;; Added input validation for oracle principal
    (asserts! (validate-address oracle) ERROR_INVALID_PARAMETER)
    (map-set verified-price-feeds oracle true)
    (ok true)
  )
)

(define-public (modify-price (token-id uint) (new-price uint))
  (begin
    (asserts! (verify-price-feed tx-sender) ERROR_NOT_AUTHORIZED)
    (asserts! (> new-price u0) ERROR_INVALID_VALUE)
    ;; Added asset existence validation
    (asserts! (token-registered token-id) ERROR_TOKEN_NOT_FOUND)
    
    (match (get-token-details token-id)
      token-info
      (begin
        (map-set digital-tokens
          { token-id: token-id }
          (merge token-info { price: new-price })
        )
        (ok true))
      ERROR_TOKEN_NOT_FOUND)
  )
)

(define-public (establish-holding (token-id uint) (collateral-amount uint) (synthetic-amount uint))
  (begin
    (asserts! (not (var-get system-frozen)) ERROR_NOT_AUTHORIZED)
    (asserts! (and (> collateral-amount u0) (> synthetic-amount u0)) ERROR_INVALID_VALUE)
    ;; Added asset existence validation
    (asserts! (token-registered token-id) ERROR_TOKEN_NOT_FOUND)
    
    (let ((token-info (unwrap! (get-token-details token-id) ERROR_TOKEN_NOT_FOUND)))
      (asserts! (get active token-info) ERROR_TOKEN_NOT_FOUND)
      
      (let ((current-ratio (compute-collateral-ratio collateral-amount synthetic-amount (get price token-info))))
        (asserts! (>= current-ratio MINIMUM_COLLATERAL_RATIO) ERROR_COLLATERAL_TOO_LOW)
        
        ;; Transfer collateral (assuming STX as collateral)
        (try! (stx-transfer? collateral-amount tx-sender (as-contract tx-sender)))
        
        ;; Update position
        (map-set account-holdings
          { user: tx-sender, token-id: token-id }
          {
            collateral-amount: collateral-amount,
            synthetic-amount: synthetic-amount,
            last-update: block-height
          }
        )
        
        ;; Update balances
        (set-token-balance tx-sender token-id synthetic-amount)
        
        ;; Update total supply
        (map-set digital-tokens
          { token-id: token-id }
          (merge token-info { total-supply: (+ (get total-supply token-info) synthetic-amount) })
        )
        (var-set aggregate-token-supply (+ (var-get aggregate-token-supply) synthetic-amount))
        
        (ok true)
      )
    )
  )
)

(define-public (terminate-holding (token-id uint))
  (begin
    ;; Added asset existence validation
    (asserts! (token-registered token-id) ERROR_TOKEN_NOT_FOUND)
    
    (let ((holding (unwrap! (get-account-holding tx-sender token-id) ERROR_HOLDING_NOT_FOUND))
          (token-info (unwrap! (get-token-details token-id) ERROR_TOKEN_NOT_FOUND)))
      
      ;; Return collateral
      (try! (as-contract (stx-transfer? (get collateral-amount holding) tx-sender tx-sender)))
      
      ;; Update balances and supply
      (set-token-balance tx-sender token-id u0)
      (map-delete account-holdings { user: tx-sender, token-id: token-id })
      
      (map-set digital-tokens
        { token-id: token-id }
        (merge token-info { total-supply: (- (get total-supply token-info) (get synthetic-amount holding)) })
      )
      (var-set aggregate-token-supply (- (var-get aggregate-token-supply) (get synthetic-amount holding)))
      
      (ok true)
    )
  )
)

(define-public (execute-liquidation (user principal) (token-id uint))
  (begin
    ;; Added input validation for user and asset-id
    (asserts! (validate-address user) ERROR_INVALID_PARAMETER)
    (asserts! (token-registered token-id) ERROR_TOKEN_NOT_FOUND)
    
    (let ((holding (unwrap! (get-account-holding user token-id) ERROR_HOLDING_NOT_FOUND))
          (token-info (unwrap! (get-token-details token-id) ERROR_TOKEN_NOT_FOUND)))
      
      (asserts! (check-liquidation-eligibility user token-id) ERROR_LIQUIDATION_LIMIT)
      
      (let ((fee-amount (/ (* (get collateral-amount holding) (var-get liquidation-fee)) u100))
            (returned-collateral (- (get collateral-amount holding) fee-amount)))
        
        ;; Transfer penalty to liquidator
        (try! (as-contract (stx-transfer? fee-amount tx-sender tx-sender)))
        
        ;; Return remaining collateral to user
        (try! (as-contract (stx-transfer? returned-collateral tx-sender user)))
        
        ;; Clear position
        (map-delete account-holdings { user: user, token-id: token-id })
        (set-token-balance user token-id u0)
        
        ;; Update supply
        (map-set digital-tokens
          { token-id: token-id }
          (merge token-info { total-supply: (- (get total-supply token-info) (get synthetic-amount holding)) })
        )
        (var-set aggregate-token-supply (- (var-get aggregate-token-supply) (get synthetic-amount holding)))
        
        (ok true)
      )
    )
  )
)

(define-public (deposit-collateral (token-id uint) (amount uint))
  (begin
    (asserts! (> amount u0) ERROR_INVALID_VALUE)
    ;; Added asset existence validation
    (asserts! (token-registered token-id) ERROR_TOKEN_NOT_FOUND)
    
    (let ((holding (unwrap! (get-account-holding tx-sender token-id) ERROR_HOLDING_NOT_FOUND)))
      (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
      
      (map-set account-holdings
        { user: tx-sender, token-id: token-id }
        (merge holding { 
          collateral-amount: (+ (get collateral-amount holding) amount),
          last-update: block-height
        })
      )
      (ok true)
    )
  )
)

(define-public (system-freeze)
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (var-set system-frozen true)
    (ok true)
  )
)

(define-public (system-resume)
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (var-set system-frozen false)
    (ok true)
  )
)