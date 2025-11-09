;; title: settlement-payouts
;; version: 1.0.0
;; summary: Automated payout system for permafrost settlement thaw exceedance
;; description: Manages parametric insurance policies and executes payouts based on deformation and TDD thresholds

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-unauthorized (err u301))
(define-constant err-policy-not-found (err u302))
(define-constant err-policy-inactive (err u303))
(define-constant err-insufficient-coverage (err u304))
(define-constant err-invalid-threshold (err u305))
(define-constant err-invalid-premium (err u306))
(define-constant err-already-claimed (err u307))
(define-constant err-threshold-not-met (err u308))
(define-constant err-insufficient-balance (err u309))
(define-constant err-policy-exists (err u310))
(define-constant err-paused (err u311))

;; Policy parameters
(define-constant min-premium u1000000)        ;; 1 STX minimum
(define-constant max-coverage u100000000000)  ;; 100,000 STX maximum
(define-constant min-threshold 100)           ;; 10cm minimum displacement
(define-constant payout-percentage u100)      ;; 100% payout ratio

;; Data Variables
(define-data-var policy-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-payouts-issued uint u0)
(define-data-var contract-paused bool false)
(define-data-var reserve-balance uint u0)

;; Data Maps

;; Policy records
(define-map policies
  uint  ;; policy-id
  {
    policy-holder: principal,
    location: (string-ascii 100),
    deformation-threshold: int,     ;; mm threshold
    tdd-threshold: uint,            ;; TDD threshold
    premium-paid: uint,             ;; STX amount
    coverage-amount: uint,          ;; STX coverage
    start-block: uint,
    end-block: uint,
    is-active: bool,
    claim-filed: bool,
    payout-issued: bool
  }
)

;; Policy holder to policy ID mapping
(define-map holder-policies
  principal
  (list 20 uint)  ;; List of policy IDs
)

;; Location to policy ID mapping
(define-map location-policies
  (string-ascii 100)
  (list 20 uint)  ;; List of policy IDs for location
)

;; Claim records
(define-map claims
  uint  ;; claim-id
  {
    policy-id: uint,
    claim-date: uint,
    deformation-value: int,
    tdd-value: uint,
    threshold-exceeded: (string-ascii 20),  ;; "deformation" or "tdd"
    payout-amount: uint,
    claim-status: (string-ascii 20)  ;; "pending", "approved", "rejected", "paid"
  }
)

;; Policy statistics
(define-map policy-stats
  principal
  {
    total-policies: uint,
    active-policies: uint,
    total-premium-paid: uint,
    total-payouts-received: uint,
    claim-count: uint
  }
)

;; Treasury reserves
(define-map treasury-ledger
  uint  ;; block height
  {
    balance: uint,
    premiums-in: uint,
    payouts-out: uint
  }
)

;; Authorized claim processors
(define-map authorized-processors
  principal
  {
    authorized-at: uint,
    claims-processed: uint,
    is-active: bool
  }
)

;; Payout history
(define-map payout-history
  { policy-id: uint, payout-number: uint }
  {
    amount: uint,
    date: uint,
    reason: (string-ascii 100)
  }
)

;; Public Functions

;; Register new policy
(define-public (register-policy
    (location (string-ascii 100))
    (deformation-threshold int)
    (tdd-threshold uint)
    (coverage-amount uint)
    (duration uint)
  )
  (let
    (
      (policy-id (+ (var-get policy-counter) u1))
      (premium (calculate-premium coverage-amount duration))
      (current-height burn-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (>= (abs-value deformation-threshold) min-threshold) err-invalid-threshold)
    (asserts! (>= premium min-premium) err-invalid-premium)
    (asserts! (<= coverage-amount max-coverage) err-insufficient-coverage)
    
    ;; Transfer premium from sender
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    
    ;; Create policy
    (map-set policies
      policy-id
      {
        policy-holder: tx-sender,
        location: location,
        deformation-threshold: deformation-threshold,
        tdd-threshold: tdd-threshold,
        premium-paid: premium,
        coverage-amount: coverage-amount,
        start-block: current-height,
        end-block: (+ current-height duration),
        is-active: true,
        claim-filed: false,
        payout-issued: false
      }
    )
    
    ;; Update mappings
    (update-holder-policies tx-sender policy-id)
    (update-location-policies location policy-id)
    (update-policy-stats tx-sender premium)
    
    ;; Update contract totals
    (var-set policy-counter policy-id)
    (var-set total-premiums-collected (+ (var-get total-premiums-collected) premium))
    (var-set reserve-balance (+ (var-get reserve-balance) premium))
    
    (ok policy-id)
  )
)

;; File claim for payout
(define-public (file-claim (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-policy-not-found))
      (claim-id (+ (var-get claim-counter) u1))
    )
    (asserts! (is-eq tx-sender (get policy-holder policy)) err-unauthorized)
    (asserts! (get is-active policy) err-policy-inactive)
    (asserts! (not (get claim-filed policy)) err-already-claimed)
    (asserts! (<= burn-block-height (get end-block policy)) err-policy-inactive)
    
    ;; Create claim record
    (map-set claims
      claim-id
      {
        policy-id: policy-id,
        claim-date: burn-block-height,
        deformation-value: 0,  ;; Will be verified by processor
        tdd-value: u0,         ;; Will be verified by processor
        threshold-exceeded: "pending",
        payout-amount: u0,
        claim-status: "pending"
      }
    )
    
    ;; Mark policy as claimed
    (map-set policies
      policy-id
      (merge policy { claim-filed: true })
    )
    
    (var-set claim-counter claim-id)
    (ok claim-id)
  )
)

;; Process payout (authorized processors only)
(define-public (process-payout
    (claim-id uint)
    (deformation-value int)
    (tdd-value uint)
    (threshold-type (string-ascii 20))
  )
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-policy-not-found))
      (policy-id (get policy-id claim))
      (policy (unwrap! (map-get? policies policy-id) err-policy-not-found))
      (threshold-met (verify-threshold policy deformation-value tdd-value))
    )
    (asserts! (is-authorized-processor tx-sender) err-unauthorized)
    (asserts! threshold-met err-threshold-not-met)
    (asserts! (not (get payout-issued policy)) err-already-claimed)
    
    (let
      (
        (payout-amount (get coverage-amount policy))
      )
      (asserts! (>= (var-get reserve-balance) payout-amount) err-insufficient-balance)
      
      ;; Execute payout
      (try! (as-contract (stx-transfer? payout-amount tx-sender (get policy-holder policy))))
      
      ;; Update claim
      (map-set claims
        claim-id
        (merge claim {
          deformation-value: deformation-value,
          tdd-value: tdd-value,
          threshold-exceeded: threshold-type,
          payout-amount: payout-amount,
          claim-status: "paid"
        })
      )
      
      ;; Update policy
      (map-set policies
        policy-id
        (merge policy { payout-issued: true, is-active: false })
      )
      
      ;; Record payout history
      (map-set payout-history
        { policy-id: policy-id, payout-number: u1 }
        {
          amount: payout-amount,
          date: burn-block-height,
          reason: threshold-type
        }
      )
      
      ;; Update totals
      (var-set total-payouts-issued (+ (var-get total-payouts-issued) payout-amount))
      (var-set reserve-balance (- (var-get reserve-balance) payout-amount))
      
      (ok payout-amount)
    )
  )
)

;; Add authorized processor
(define-public (add-processor (processor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-processors
      processor
      {
        authorized-at: burn-block-height,
        claims-processed: u0,
        is-active: true
      }
    )
    (ok true)
  )
)

;; Cancel policy (before expiration)
(define-public (cancel-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-policy-not-found))
    )
    (asserts! (is-eq tx-sender (get policy-holder policy)) err-unauthorized)
    (asserts! (get is-active policy) err-policy-inactive)
    (asserts! (not (get claim-filed policy)) err-already-claimed)
    
    ;; Calculate refund (50% of premium)
    (let
      (
        (refund-amount (/ (get premium-paid policy) u2))
      )
      (try! (as-contract (stx-transfer? refund-amount tx-sender (get policy-holder policy))))
      
      (map-set policies
        policy-id
        (merge policy { is-active: false })
      )
      
      (ok refund-amount)
    )
  )
)

;; Pause contract (emergency)
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Unpause contract
(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Add funds to reserve
(define-public (add-reserve (amount uint))
  (begin
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set reserve-balance (+ (var-get reserve-balance) amount))
    (ok true)
  )
)

;; Read-only Functions

;; Get policy details
(define-read-only (get-policy (policy-id uint))
  (map-get? policies policy-id)
)

;; Get claim details
(define-read-only (get-claim (claim-id uint))
  (map-get? claims claim-id)
)

;; Get policies for holder
(define-read-only (get-holder-policies (holder principal))
  (map-get? holder-policies holder)
)

;; Get policies for location
(define-read-only (get-location-policies (location (string-ascii 100)))
  (map-get? location-policies location)
)

;; Get policy stats
(define-read-only (get-policy-stats (holder principal))
  (map-get? policy-stats holder)
)

;; Get payout history
(define-read-only (get-payout-history (policy-id uint) (payout-number uint))
  (map-get? payout-history { policy-id: policy-id, payout-number: payout-number })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-policies: (var-get policy-counter),
    total-claims: (var-get claim-counter),
    total-premiums: (var-get total-premiums-collected),
    total-payouts: (var-get total-payouts-issued),
    reserve-balance: (var-get reserve-balance),
    is-paused: (var-get contract-paused)
  }
)

;; Check if policy is eligible for payout
(define-read-only (is-eligible-for-payout (policy-id uint))
  (match (map-get? policies policy-id)
    policy
      (and
        (get is-active policy)
        (not (get payout-issued policy))
        (<= burn-block-height (get end-block policy))
      )
    false
  )
)

;; Private Functions

;; Calculate premium based on coverage and duration
(define-private (calculate-premium (coverage uint) (duration uint))
  ;; Simple calculation: 5% of coverage amount
  (/ (* coverage u5) u100)
)

;; Verify if threshold is met
(define-private (verify-threshold
    (policy { policy-holder: principal, location: (string-ascii 100), deformation-threshold: int, 
              tdd-threshold: uint, premium-paid: uint, coverage-amount: uint, start-block: uint, 
              end-block: uint, is-active: bool, claim-filed: bool, payout-issued: bool })
    (deformation-value int)
    (tdd-value uint)
  )
  (or
    (>= (abs-value deformation-value) (abs-value (get deformation-threshold policy)))
    (>= tdd-value (get tdd-threshold policy))
  )
)

;; Calculate absolute value
(define-private (abs-value (value int))
  (if (< value 0)
    (* value -1)
    value
  )
)

;; Update holder policies list
(define-private (update-holder-policies (holder principal) (policy-id uint))
  (match (map-get? holder-policies holder)
    existing-policies
      (map-set holder-policies
        holder
        (unwrap-panic (as-max-len? (append existing-policies policy-id) u20))
      )
    ;; Initialize with first policy
    (map-set holder-policies
      holder
      (list policy-id)
    )
  )
)

;; Update location policies list
(define-private (update-location-policies (location (string-ascii 100)) (policy-id uint))
  (match (map-get? location-policies location)
    existing-policies
      (map-set location-policies
        location
        (unwrap-panic (as-max-len? (append existing-policies policy-id) u20))
      )
    ;; Initialize with first policy
    (map-set location-policies
      location
      (list policy-id)
    )
  )
)

;; Update policy statistics
(define-private (update-policy-stats (holder principal) (premium uint))
  (match (map-get? policy-stats holder)
    stats
      (map-set policy-stats
        holder
        {
          total-policies: (+ (get total-policies stats) u1),
          active-policies: (+ (get active-policies stats) u1),
          total-premium-paid: (+ (get total-premium-paid stats) premium),
          total-payouts-received: (get total-payouts-received stats),
          claim-count: (get claim-count stats)
        }
      )
    ;; Initialize stats
    (map-set policy-stats
      holder
      {
        total-policies: u1,
        active-policies: u1,
        total-premium-paid: premium,
        total-payouts-received: u0,
        claim-count: u0
      }
    )
  )
)

;; Check if processor is authorized
(define-private (is-authorized-processor (processor principal))
  (match (map-get? authorized-processors processor)
    processor-data
      (get is-active processor-data)
    false
  )
)

