;; title: insar-deformation-oracle
;; version: 1.0.0
;; summary: Sentinel-1 InSAR vertical displacement oracle for permafrost monitoring
;; description: Records and manages vertical ground displacement data from satellite interferometry

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-displacement (err u102))
(define-constant err-invalid-confidence (err u103))
(define-constant err-location-not-found (err u104))
(define-constant err-stale-data (err u105))
(define-constant err-oracle-exists (err u106))
(define-constant err-oracle-not-found (err u107))

;; Maximum displacement in millimeters (+/-10 meters)
(define-constant max-displacement-abs 10000)

;; Minimum confidence level (0-100%)
(define-constant min-confidence u50)

;; Data staleness threshold (blocks)
(define-constant staleness-threshold u4320) ;; ~30 days at 10 min/block

;; Data Variables
(define-data-var measurement-counter uint u0)
(define-data-var oracle-counter uint u0)

;; Data Maps

;; Authorized oracles who can submit data
(define-map authorized-oracles
  principal
  {
    oracle-id: uint,
    authorized-at: uint,
    submissions: uint,
    is-active: bool
  }
)

;; Deformation measurements by location
(define-map deformation-data
  (string-ascii 100)
  {
    displacement: int,           ;; Vertical displacement in millimeters
    confidence: uint,            ;; Confidence level 0-100
    measurement-date: uint,      ;; Block height
    oracle: principal,           ;; Data submitter
    measurement-id: uint,        ;; Unique measurement ID
    latitude: int,               ;; Latitude * 1000000 for precision
    longitude: int               ;; Longitude * 1000000 for precision
  }
)

;; Historical measurements for each location
(define-map measurement-history
  { location: (string-ascii 100), measurement-id: uint }
  {
    displacement: int,
    confidence: uint,
    timestamp: uint,
    oracle: principal
  }
)

;; Location metadata
(define-map location-metadata
  (string-ascii 100)
  {
    first-measurement: uint,
    last-measurement: uint,
    total-measurements: uint,
    average-displacement: int,
    is-monitored: bool
  }
)

;; Oracle performance tracking
(define-map oracle-stats
  principal
  {
    total-submissions: uint,
    last-submission: uint,
    rejected-submissions: uint,
    reputation-score: uint
  }
)

;; Public Functions

;; Add authorized oracle
(define-public (add-oracle (oracle principal))
  (let
    (
      (new-oracle-id (+ (var-get oracle-counter) u1))
      (current-height burn-block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? authorized-oracles oracle)) err-oracle-exists)
    
    (map-set authorized-oracles
      oracle
      {
        oracle-id: new-oracle-id,
        authorized-at: current-height,
        submissions: u0,
        is-active: true
      }
    )
    (var-set oracle-counter new-oracle-id)
    (ok new-oracle-id)
  )
)

;; Remove oracle authorization
(define-public (deactivate-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (match (map-get? authorized-oracles oracle)
      oracle-data
        (begin
          (map-set authorized-oracles
            oracle
            (merge oracle-data { is-active: false })
          )
          (ok true)
        )
      err-oracle-not-found
    )
  )
)

;; Submit deformation measurement
(define-public (submit-deformation 
    (location (string-ascii 100))
    (displacement int)
    (confidence uint)
    (latitude int)
    (longitude int)
  )
  (begin
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (asserts! (is-valid-displacement displacement) err-invalid-displacement)
    (asserts! (>= confidence min-confidence) err-invalid-confidence)
    (asserts! (<= confidence u100) err-invalid-confidence)
    
    (let
      (
        (measurement-id (+ (var-get measurement-counter) u1))
        (current-block burn-block-height)
      )
      ;; Update main deformation data
      (map-set deformation-data
        location
        {
          displacement: displacement,
          confidence: confidence,
          measurement-date: current-block,
          oracle: tx-sender,
          measurement-id: measurement-id,
          latitude: latitude,
          longitude: longitude
        }
      )
      
      ;; Store in measurement history
      (map-set measurement-history
        { location: location, measurement-id: measurement-id }
        {
          displacement: displacement,
          confidence: confidence,
          timestamp: current-block,
          oracle: tx-sender
        }
      )
      
      ;; Update location metadata
      (update-location-metadata location measurement-id displacement)
      
      ;; Update oracle stats
      (update-oracle-stats tx-sender)
      
      ;; Increment counter
      (var-set measurement-counter measurement-id)
      
      (ok measurement-id)
    )
  )
)

;; Batch submit multiple measurements
(define-public (batch-submit-measurements
    (locations (list 10 (string-ascii 100)))
    (displacements (list 10 int))
    (confidences (list 10 uint))
    (latitudes (list 10 int))
    (longitudes (list 10 int))
  )
  (begin
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (ok (map process-measurement locations displacements confidences latitudes longitudes))
  )
)

;; Enable monitoring for a location
(define-public (enable-location-monitoring (location (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (match (map-get? location-metadata location)
      metadata
        (begin
          (map-set location-metadata
            location
            (merge metadata { is-monitored: true })
          )
          (ok true)
        )
      ;; Initialize if doesn't exist
      (begin
        (map-set location-metadata
          location
          {
            first-measurement: u0,
            last-measurement: u0,
            total-measurements: u0,
            average-displacement: 0,
            is-monitored: true
          }
        )
        (ok true)
      )
    )
  )
)

;; Read-only Functions

;; Get deformation data for a location
(define-read-only (get-deformation (location (string-ascii 100)))
  (map-get? deformation-data location)
)

;; Get historical measurement
(define-read-only (get-historical-measurement
    (location (string-ascii 100))
    (measurement-id uint)
  )
  (map-get? measurement-history { location: location, measurement-id: measurement-id })
)

;; Get location metadata
(define-read-only (get-location-metadata (location (string-ascii 100)))
  (map-get? location-metadata location)
)

;; Check if data is stale
(define-read-only (is-data-stale (location (string-ascii 100)))
  (match (map-get? deformation-data location)
    data
      (> (- burn-block-height (get measurement-date data)) staleness-threshold)
    true
  )
)

;; Get oracle info
(define-read-only (get-oracle-info (oracle principal))
  (map-get? authorized-oracles oracle)
)

;; Get oracle statistics
(define-read-only (get-oracle-stats (oracle principal))
  (map-get? oracle-stats oracle)
)

;; Check if displacement exceeds threshold
(define-read-only (check-threshold
    (location (string-ascii 100))
    (threshold int)
  )
  (match (map-get? deformation-data location)
    data
      (>= (abs-value (get displacement data)) (abs-value threshold))
    false
  )
)

;; Get current measurement counter
(define-read-only (get-measurement-count)
  (var-get measurement-counter)
)

;; Private Functions

;; Check if sender is authorized oracle
(define-private (is-authorized-oracle (oracle principal))
  (match (map-get? authorized-oracles oracle)
    oracle-data
      (get is-active oracle-data)
    false
  )
)

;; Validate displacement value
(define-private (is-valid-displacement (displacement int))
  (and
    (>= displacement (* max-displacement-abs -1))
    (<= displacement max-displacement-abs)
  )
)

;; Update location metadata
(define-private (update-location-metadata
    (location (string-ascii 100))
    (measurement-id uint)
    (displacement int)
  )
  (match (map-get? location-metadata location)
    metadata
      (let
        (
          (new-total (+ (get total-measurements metadata) u1))
          (old-avg (get average-displacement metadata))
          (new-avg (/ (+ (* old-avg (to-int (get total-measurements metadata))) displacement) (to-int new-total)))
        )
        (map-set location-metadata
          location
          {
            first-measurement: (if (is-eq (get first-measurement metadata) u0) measurement-id (get first-measurement metadata)),
            last-measurement: measurement-id,
            total-measurements: new-total,
            average-displacement: new-avg,
            is-monitored: (get is-monitored metadata)
          }
        )
      )
    ;; Initialize metadata if doesn't exist
    (map-set location-metadata
      location
      {
        first-measurement: measurement-id,
        last-measurement: measurement-id,
        total-measurements: u1,
        average-displacement: displacement,
        is-monitored: false
      }
    )
  )
)

;; Update oracle statistics
(define-private (update-oracle-stats (oracle principal))
  (match (map-get? oracle-stats oracle)
    stats
      (let
        (
          (new-score (+ (get reputation-score stats) u1))
          (capped-score (if (> new-score u100) u100 new-score))
        )
        (map-set oracle-stats
          oracle
          {
            total-submissions: (+ (get total-submissions stats) u1),
            last-submission: burn-block-height,
            rejected-submissions: (get rejected-submissions stats),
            reputation-score: capped-score
          }
        )
      )
    ;; Initialize stats if doesn't exist
    (map-set oracle-stats
      oracle
      {
        total-submissions: u1,
        last-submission: burn-block-height,
        rejected-submissions: u0,
        reputation-score: u100
      }
    )
  )
)

;; Process single measurement for batch operations
(define-private (process-measurement
    (location (string-ascii 100))
    (displacement int)
    (confidence uint)
    (latitude int)
    (longitude int)
  )
  (if (and (is-valid-displacement displacement) (>= confidence min-confidence))
    location
    ""
  )
)

;; Calculate absolute value
(define-private (abs-value (value int))
  (if (< value 0)
    (* value -1)
    value
  )
)

