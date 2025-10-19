;; event-revenue-protection
;; Automated compensation for ticket refunds and lost revenue due to weather-cancelled games

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-POLICY-NOT-FOUND (err u201))
(define-constant ERR-INSUFFICIENT-FUNDS (err u202))
(define-constant ERR-POLICY-EXPIRED (err u203))
(define-constant ERR-CLAIM-ALREADY-PROCESSED (err u204))
(define-constant ERR-INVALID-POLICY-TERMS (err u205))
(define-constant ERR-POLICY-ALREADY-EXISTS (err u206))
(define-constant ERR-CLAIM-CONDITIONS-NOT-MET (err u207))
(define-constant ERR-TRANSFER-FAILED (err u208))
(define-constant ERR-INVALID-AMOUNT (err u209))

;; Contract owner and authorized parties
(define-constant CONTRACT-OWNER tx-sender)
(define-data-var authorized-assessors (list 10 principal) (list))
(define-data-var contract-balance uint u0)
(define-data-var total-policies-issued uint u0)
(define-data-var total-claims-paid uint u0)

;; Policy structure
(define-map insurance-policies
  uint  ;; policy-id
  {
    venue-id: (string-ascii 50),
    event-name: (string-ascii 100),
    policyholder: principal,
    coverage-amount: uint,      ;; Maximum payout amount in microSTX
    premium-paid: uint,         ;; Premium amount paid
    event-date: uint,           ;; Scheduled event date (block height)
    coverage-start: uint,       ;; Coverage period start
    coverage-end: uint,         ;; Coverage period end
    policy-status: uint,        ;; 0=active, 1=claimed, 2=expired, 3=cancelled
    weather-thresholds: {
      max-wind-trigger: uint,
      min-visibility-trigger: uint,
      max-precipitation-trigger: uint,
      temperature-range: { min: int, max: int }
    },
    created-at: uint,
    is-active: bool
  }
)

;; Policy claims tracking
(define-map policy-claims
  uint  ;; policy-id
  {
    claim-amount: uint,
    claim-date: uint,
    weather-conditions: {
      temperature: int,
      precipitation: uint,
      wind-speed: uint,
      visibility: uint
    },
    assessor: principal,
    claim-status: uint,         ;; 0=pending, 1=approved, 2=rejected, 3=paid
    payout-amount: uint,
    processed-at: uint,
    claim-reason: (string-ascii 200)
  }
)

;; Revenue loss categories and multipliers
(define-map revenue-categories
  (string-ascii 30)  ;; category name
  {
    base-multiplier: uint,      ;; Base payout multiplier (percentage * 100)
    max-coverage: uint,         ;; Maximum coverage for this category
    risk-adjustment: uint,      ;; Risk-based adjustment factor
    is-active: bool
  }
)

;; Policy pricing factors
(define-map pricing-factors
  (string-ascii 50)  ;; venue-id or sport-type
  {
    base-premium-rate: uint,    ;; Base premium as percentage of coverage * 100
    seasonal-adjustment: uint,  ;; Seasonal risk adjustment
    historical-claims-ratio: uint,  ;; Claims-to-premium ratio * 100
    venue-risk-score: uint,     ;; Overall venue risk score (0-100)
    last-updated: uint
  }
)

;; Policyholder registry and balances
(define-map policyholder-info
  principal
  {
    total-policies: uint,
    total-premiums-paid: uint,
    total-claims-received: uint,
    active-policies: uint,
    risk-rating: uint,          ;; Risk rating based on claim history
    registration-date: uint
  }
)

;; Premium escrow for pending policies
(define-map premium-escrow
  uint  ;; policy-id
  {
    amount: uint,
    holder: principal,
    escrow-date: uint,
    release-date: uint
  }
)

;; Policy status constants
(define-constant POLICY-ACTIVE u0)
(define-constant POLICY-CLAIMED u1)
(define-constant POLICY-EXPIRED u2)
(define-constant POLICY-CANCELLED u3)

;; Claim status constants
(define-constant CLAIM-PENDING u0)
(define-constant CLAIM-APPROVED u1)
(define-constant CLAIM-REJECTED u2)
(define-constant CLAIM-PAID u3)

;; Coverage periods (in blocks)
(define-constant STANDARD-COVERAGE-PERIOD u144)  ;; ~24 hours
(define-constant MAX-COVERAGE-PERIOD u1008)      ;; ~1 week
(define-constant MIN-COVERAGE-PERIOD u6)         ;; ~1 hour

;; Helper function to check if caller is authorized assessor
(define-private (is-authorized-assessor (caller principal))
  (or (is-eq caller CONTRACT-OWNER)
      (is-some (index-of (var-get authorized-assessors) caller))))

;; Helper function to validate policy terms
(define-private (is-valid-policy-terms (coverage uint) (premium uint) (duration uint))
  (and
    (> coverage u0)
    (> premium u0)
    (and (>= duration MIN-COVERAGE-PERIOD) (<= duration MAX-COVERAGE-PERIOD))
    (>= coverage (* premium u5))))  ;; Coverage should be at least 5x premium

;; Helper function to calculate premium based on risk factors
(define-private (calculate-premium (venue-id (string-ascii 50)) (coverage-amount uint) (duration uint))
  (let ((base-rate u300))  ;; 3% base rate
    (/ (* coverage-amount base-rate duration) (* u100 STANDARD-COVERAGE-PERIOD))))

;; Helper function to check weather trigger conditions
(define-private (check-weather-triggers 
  (policy-thresholds { max-wind-trigger: uint, min-visibility-trigger: uint, max-precipitation-trigger: uint, temperature-range: { min: int, max: int } })
  (weather { temperature: int, precipitation: uint, wind-speed: uint, visibility: uint }))
  (or
    (> (get wind-speed weather) (get max-wind-trigger policy-thresholds))
    (< (get visibility weather) (get min-visibility-trigger policy-thresholds))
    (> (get precipitation weather) (get max-precipitation-trigger policy-thresholds))
    (< (get temperature weather) (get min (get temperature-range policy-thresholds)))
    (> (get temperature weather) (get max (get temperature-range policy-thresholds)))))

;; Add authorized claim assessor
(define-public (add-assessor (assessor principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (let ((current-assessors (var-get authorized-assessors)))
      (asserts! (< (len current-assessors) u10) ERR-POLICY-ALREADY-EXISTS)
      (asserts! (is-none (index-of current-assessors assessor)) ERR-POLICY-ALREADY-EXISTS)
      (var-set authorized-assessors (unwrap! (as-max-len? (append current-assessors assessor) u10) ERR-POLICY-ALREADY-EXISTS))
      (ok true))))

;; Initialize revenue categories
(define-public (set-revenue-category
  (category (string-ascii 30))
  (multiplier uint) (max-coverage uint) (risk-adj uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (> multiplier u0) (> max-coverage u0)) ERR-INVALID-POLICY-TERMS)
    (map-set revenue-categories category {
      base-multiplier: multiplier,
      max-coverage: max-coverage,
      risk-adjustment: risk-adj,
      is-active: true
    })
    (ok true)))

;; Create new insurance policy
(define-public (create-policy
  (venue-id (string-ascii 50))
  (event-name (string-ascii 100))
  (coverage-amount uint)
  (event-date uint)
  (coverage-duration uint)
  (weather-thresholds { max-wind-trigger: uint, min-visibility-trigger: uint, max-precipitation-trigger: uint, temperature-range: { min: int, max: int } }))
  (let (
    (policy-id (+ (var-get total-policies-issued) u1))
    (premium (calculate-premium venue-id coverage-amount coverage-duration))
    (coverage-start (- event-date coverage-duration))
    (coverage-end (+ event-date coverage-duration))
  )
    (begin
      (asserts! (is-valid-policy-terms coverage-amount premium coverage-duration) ERR-INVALID-POLICY-TERMS)
      (asserts! (> event-date stacks-block-height) ERR-INVALID-POLICY-TERMS)
      
      ;; Transfer premium to contract
      (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
      
      ;; Create policy
      (map-set insurance-policies policy-id {
        venue-id: venue-id,
        event-name: event-name,
        policyholder: tx-sender,
        coverage-amount: coverage-amount,
        premium-paid: premium,
        event-date: event-date,
        coverage-start: coverage-start,
        coverage-end: coverage-end,
        policy-status: POLICY-ACTIVE,
        weather-thresholds: weather-thresholds,
        created-at: stacks-block-height,
        is-active: true
      })
      
      ;; Update policyholder info
      (map-set policyholder-info tx-sender {
        total-policies: (+ (default-to u0 (get total-policies (map-get? policyholder-info tx-sender))) u1),
        total-premiums-paid: (+ (default-to u0 (get total-premiums-paid (map-get? policyholder-info tx-sender))) premium),
        total-claims-received: (default-to u0 (get total-claims-received (map-get? policyholder-info tx-sender))),
        active-policies: (+ (default-to u0 (get active-policies (map-get? policyholder-info tx-sender))) u1),
        risk-rating: (default-to u50 (get risk-rating (map-get? policyholder-info tx-sender))),
        registration-date: (default-to stacks-block-height (get registration-date (map-get? policyholder-info tx-sender)))
      })
      
      ;; Update contract state
      (var-set total-policies-issued policy-id)
      (var-set contract-balance (+ (var-get contract-balance) premium))
      
      (ok policy-id))))

;; Submit insurance claim
(define-public (submit-claim
  (policy-id uint)
  (weather-conditions { temperature: int, precipitation: uint, wind-speed: uint, visibility: uint })
  (claim-reason (string-ascii 200)))
  (let ((policy (unwrap! (map-get? insurance-policies policy-id) ERR-POLICY-NOT-FOUND)))
    (begin
      (asserts! (is-eq (get policyholder policy) tx-sender) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get policy-status policy) POLICY-ACTIVE) ERR-POLICY-EXPIRED)
      (asserts! (is-none (map-get? policy-claims policy-id)) ERR-CLAIM-ALREADY-PROCESSED)
      (asserts! (and (>= stacks-block-height (get coverage-start policy))
                     (<= stacks-block-height (get coverage-end policy))) ERR-POLICY-EXPIRED)
      
      ;; Check if weather conditions meet trigger criteria
      (asserts! (check-weather-triggers (get weather-thresholds policy) weather-conditions) ERR-CLAIM-CONDITIONS-NOT-MET)
      
      ;; Create claim record
      (map-set policy-claims policy-id {
        claim-amount: (get coverage-amount policy),
        claim-date: stacks-block-height,
        weather-conditions: weather-conditions,
        assessor: CONTRACT-OWNER,
        claim-status: CLAIM-PENDING,
        payout-amount: u0,
        processed-at: u0,
        claim-reason: claim-reason
      })
      
      (ok true))))

;; Process insurance claim (assessor function)
(define-public (process-claim (policy-id uint) (approved bool) (payout-amount uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-id) ERR-POLICY-NOT-FOUND))
    (claim (unwrap! (map-get? policy-claims policy-id) ERR-POLICY-NOT-FOUND))
  )
    (begin
      (asserts! (is-authorized-assessor tx-sender) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get claim-status claim) CLAIM-PENDING) ERR-CLAIM-ALREADY-PROCESSED)
      
      (if approved
        (begin
          (asserts! (and (> payout-amount u0) (<= payout-amount (get coverage-amount policy))) ERR-INVALID-AMOUNT)
          (asserts! (>= (var-get contract-balance) payout-amount) ERR-INSUFFICIENT-FUNDS)
          
          ;; Transfer payout to policyholder
          (try! (as-contract (stx-transfer? payout-amount tx-sender (get policyholder policy))))
          
          ;; Update claim status
          (map-set policy-claims policy-id {
            claim-amount: (get claim-amount claim),
            claim-date: (get claim-date claim),
            weather-conditions: (get weather-conditions claim),
            assessor: tx-sender,
            claim-status: CLAIM-PAID,
            payout-amount: payout-amount,
            processed-at: stacks-block-height,
            claim-reason: (get claim-reason claim)
          })
          
          ;; Update policy status
          (map-set insurance-policies policy-id (merge policy { policy-status: POLICY-CLAIMED, is-active: false }))
          
          ;; Update contract balances
          (var-set contract-balance (- (var-get contract-balance) payout-amount))
          (var-set total-claims-paid (+ (var-get total-claims-paid) payout-amount))
        )
        ;; Claim rejected
        (map-set policy-claims policy-id (merge claim { claim-status: CLAIM-REJECTED, assessor: tx-sender, processed-at: stacks-block-height }))
      )
      
      (ok approved))))

;; Cancel policy (before event)
(define-public (cancel-policy (policy-id uint))
  (let ((policy (unwrap! (map-get? insurance-policies policy-id) ERR-POLICY-NOT-FOUND)))
    (begin
      (asserts! (is-eq (get policyholder policy) tx-sender) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get policy-status policy) POLICY-ACTIVE) ERR-POLICY-EXPIRED)
      (asserts! (> (get event-date policy) stacks-block-height) ERR-POLICY-EXPIRED)
      
      ;; Calculate refund (90% of premium)
      (let ((refund-amount (/ (* (get premium-paid policy) u90) u100)))
        ;; Transfer refund
        (try! (as-contract (stx-transfer? refund-amount tx-sender (get policyholder policy))))
        
        ;; Update policy status
        (map-set insurance-policies policy-id (merge policy { policy-status: POLICY-CANCELLED, is-active: false }))
        
        ;; Update contract balance
        (var-set contract-balance (- (var-get contract-balance) refund-amount))
        
        (ok refund-amount)))))

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (map-get? insurance-policies policy-id))

;; Get claim details
(define-read-only (get-claim (policy-id uint))
  (map-get? policy-claims policy-id))

;; Get policyholder information
(define-read-only (get-policyholder-info (holder principal))
  (map-get? policyholder-info holder))

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies-issued),
    total-claims-paid: (var-get total-claims-paid),
    contract-balance: (var-get contract-balance),
    authorized-assessors: (len (var-get authorized-assessors))
  })

;; Check policy eligibility for claim
(define-read-only (check-claim-eligibility (policy-id uint))
  (match (map-get? insurance-policies policy-id)
    policy
      (and
        (is-eq (get policy-status policy) POLICY-ACTIVE)
        (>= stacks-block-height (get coverage-start policy))
        (<= stacks-block-height (get coverage-end policy))
        (is-none (map-get? policy-claims policy-id)))
    false))

;; Get premium quote
(define-read-only (get-premium-quote (venue-id (string-ascii 50)) (coverage-amount uint) (duration uint))
  (calculate-premium venue-id coverage-amount duration))

;; Get active policies for holder
(define-read-only (get-active-policies-count (holder principal))
  (default-to u0 (get active-policies (map-get? policyholder-info holder))))

