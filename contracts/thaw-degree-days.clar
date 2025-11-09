;; title: thaw-degree-days
;; version: 1.0.0
;; summary: Cumulative thaw index and active-layer thickness monitoring
;; description: Tracks temperature data to calculate thaw degree days and predict permafrost thaw risk

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-unauthorized (err u201))
(define-constant err-invalid-tdd (err u202))
(define-constant err-invalid-date (err u203))
(define-constant err-location-not-found (err u204))
(define-constant err-data-exists (err u205))
(define-constant err-invalid-temperature (err u206))
(define-constant err-monitor-not-found (err u207))

;; Temperature limits in Celsius * 10 for precision
(define-constant max-temperature 500)   ;; 50C
(define-constant min-temperature -800)  ;; -80C
(define-constant freezing-point 0)      ;; 0C

;; Active layer thickness calculation constants
(define-constant e-factor u25)          ;; E-factor for Stefan equation (scaled)
(define-constant thermal-conductivity u15) ;; Thermal conductivity coefficient

;; Data Variables
(define-data-var tdd-record-counter uint u0)
(define-data-var monitor-counter uint u0)
(define-data-var total-locations uint u0)

;; Data Maps

;; Authorized temperature monitors
(define-map authorized-monitors
  principal
  {
    monitor-id: uint,
    authorized-at: uint,
    location: (string-ascii 100),
    submissions: uint,
    is-active: bool
  }
)

;; TDD data by location and date
(define-map tdd-data
  { location: (string-ascii 100), date: uint }
  {
    cumulative-tdd: uint,        ;; Cumulative degree-days above 0C
    daily-avg-temp: int,         ;; Daily average temperature * 10
    measurement-count: uint,     ;; Number of measurements for the day
    monitor: principal,          ;; Data submitter
    record-id: uint,            ;; Unique record ID
    active-layer-estimate: uint  ;; Estimated active layer thickness in cm
  }
)

;; Latest TDD for each location
(define-map latest-tdd
  (string-ascii 100)
  {
    cumulative-tdd: uint,
    last-update: uint,
    current-date: uint,
    active-layer-thickness: uint,
    seasonal-peak-tdd: uint,
    year: uint
  }
)

;; Location climate metadata
(define-map location-climate
  (string-ascii 100)
  {
    first-record: uint,
    last-record: uint,
    total-records: uint,
    average-annual-tdd: uint,
    max-recorded-tdd: uint,
    latitude: int,
    longitude: int,
    is-monitored: bool
  }
)

;; Historical seasonal peaks
(define-map seasonal-peaks
  { location: (string-ascii 100), year: uint }
  {
    peak-tdd: uint,
    peak-date: uint,
    max-active-layer: uint
  }
)

;; Monitor performance tracking
(define-map monitor-stats
  principal
  {
    total-submissions: uint,
    last-submission: uint,
    locations-covered: uint,
    accuracy-score: uint
  }
)

;; Thaw risk categories by TDD threshold
(define-map risk-thresholds
  (string-ascii 20)
  {
    min-tdd: uint,
    max-tdd: uint,
    risk-level: uint,  ;; 1=low, 2=moderate, 3=high, 4=severe
    description: (string-ascii 100)
  }
)

;; Public Functions

;; Add authorized temperature monitor
(define-public (add-monitor (monitor principal) (location (string-ascii 100)))
  (let
    (
      (new-monitor-id (+ (var-get monitor-counter) u1))
      (current-height burn-block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? authorized-monitors monitor)) err-data-exists)
    
    (map-set authorized-monitors
      monitor
      {
        monitor-id: new-monitor-id,
        authorized-at: current-height,
        location: location,
        submissions: u0,
        is-active: true
      }
    )
    (var-set monitor-counter new-monitor-id)
    (ok new-monitor-id)
  )
)

;; Deactivate monitor
(define-public (deactivate-monitor (monitor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (match (map-get? authorized-monitors monitor)
      monitor-data
        (begin
          (map-set authorized-monitors
            monitor
            (merge monitor-data { is-active: false })
          )
          (ok true)
        )
      err-monitor-not-found
    )
  )
)

;; Submit TDD data
(define-public (submit-tdd-data
    (location (string-ascii 100))
    (cumulative-tdd uint)
    (date uint)
    (daily-avg-temp int)
  )
  (begin
    (asserts! (is-authorized-monitor tx-sender) err-unauthorized)
    (asserts! (is-valid-temperature daily-avg-temp) err-invalid-temperature)
    (asserts! (> date u0) err-invalid-date)
    
    (let
      (
        (record-id (+ (var-get tdd-record-counter) u1))
        (active-layer (* cumulative-tdd e-factor))  ;; Simplified calculation
      )
      ;; Store TDD data
      (map-set tdd-data
        { location: location, date: date }
        {
          cumulative-tdd: cumulative-tdd,
          daily-avg-temp: daily-avg-temp,
          measurement-count: u1,
          monitor: tx-sender,
          record-id: record-id,
          active-layer-estimate: active-layer
        }
      )
      
      ;; Update latest TDD
      (update-latest-tdd location cumulative-tdd date active-layer)
      
      ;; Update climate metadata
      (update-climate-metadata location record-id cumulative-tdd)
      
      ;; Update monitor stats
      (update-monitor-stats tx-sender location)
      
      ;; Increment counter
      (var-set tdd-record-counter record-id)
      
      (ok record-id)
    )
  )
)

;; Batch submit TDD data for multiple locations
(define-public (batch-submit-tdd
    (locations (list 5 (string-ascii 100)))
    (cumulative-tdds (list 5 uint))
    (dates (list 5 uint))
    (daily-temps (list 5 int))
  )
  (begin
    (asserts! (is-authorized-monitor tx-sender) err-unauthorized)
    (ok (map process-tdd-submission locations cumulative-tdds dates daily-temps))
  )
)

;; Set risk threshold
(define-public (set-risk-threshold
    (category (string-ascii 20))
    (min-tdd uint)
    (max-tdd uint)
    (risk-level uint)
    (description (string-ascii 100))
  )
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set risk-thresholds
      category
      {
        min-tdd: min-tdd,
        max-tdd: max-tdd,
        risk-level: risk-level,
        description: description
      }
    )
    (ok true)
  )
)

;; Initialize location monitoring
(define-public (initialize-location
    (location (string-ascii 100))
    (latitude int)
    (longitude int)
  )
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set location-climate
      location
      {
        first-record: u0,
        last-record: u0,
        total-records: u0,
        average-annual-tdd: u0,
        max-recorded-tdd: u0,
        latitude: latitude,
        longitude: longitude,
        is-monitored: true
      }
    )
    (var-set total-locations (+ (var-get total-locations) u1))
    (ok true)
  )
)

;; Record seasonal peak
(define-public (record-seasonal-peak
    (location (string-ascii 100))
    (year uint)
    (peak-tdd uint)
    (max-active-layer uint)
  )
  (begin
    (asserts! (is-authorized-monitor tx-sender) err-unauthorized)
    
    (map-set seasonal-peaks
      { location: location, year: year }
      {
        peak-tdd: peak-tdd,
        peak-date: burn-block-height,
        max-active-layer: max-active-layer
      }
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get TDD data for location and date
(define-read-only (get-tdd-data (location (string-ascii 100)) (date uint))
  (map-get? tdd-data { location: location, date: date })
)

;; Get latest TDD for location
(define-read-only (get-latest-tdd (location (string-ascii 100)))
  (map-get? latest-tdd location)
)

;; Get location climate info
(define-read-only (get-location-climate (location (string-ascii 100)))
  (map-get? location-climate location)
)

;; Get seasonal peak
(define-read-only (get-seasonal-peak (location (string-ascii 100)) (year uint))
  (map-get? seasonal-peaks { location: location, year: year })
)

;; Get risk threshold
(define-read-only (get-risk-threshold (category (string-ascii 20)))
  (map-get? risk-thresholds category)
)

;; Check if TDD exceeds threshold
(define-read-only (check-tdd-threshold
    (location (string-ascii 100))
    (threshold uint)
  )
  (match (map-get? latest-tdd location)
    data
      (>= (get cumulative-tdd data) threshold)
    false
  )
)

;; Calculate risk level based on current TDD
(define-read-only (get-current-risk-level (location (string-ascii 100)))
  (match (map-get? latest-tdd location)
    data
      (let
        (
          (current-tdd (get cumulative-tdd data))
        )
        (if (<= current-tdd u500)
          u1  ;; Low risk
          (if (<= current-tdd u1000)
            u2  ;; Moderate risk
            (if (<= current-tdd u2000)
              u3  ;; High risk
              u4  ;; Severe risk
            )
          )
        )
      )
    u0  ;; No data
  )
)

;; Get monitor info
(define-read-only (get-monitor-info (monitor principal))
  (map-get? authorized-monitors monitor)
)

;; Get monitor statistics
(define-read-only (get-monitor-stats (monitor principal))
  (map-get? monitor-stats monitor)
)

;; Get total record count
(define-read-only (get-total-records)
  (var-get tdd-record-counter)
)

;; Private Functions

;; Check if sender is authorized monitor
(define-private (is-authorized-monitor (monitor principal))
  (match (map-get? authorized-monitors monitor)
    monitor-data
      (get is-active monitor-data)
    false
  )
)

;; Validate temperature
(define-private (is-valid-temperature (temp int))
  (and
    (>= temp min-temperature)
    (<= temp max-temperature)
  )
)

;; Update latest TDD for location
(define-private (update-latest-tdd
    (location (string-ascii 100))
    (cumulative-tdd uint)
    (date uint)
    (active-layer uint)
  )
  (match (map-get? latest-tdd location)
    existing
      (let
        (
          (new-peak (if (> cumulative-tdd (get seasonal-peak-tdd existing)) 
                       cumulative-tdd 
                       (get seasonal-peak-tdd existing)))
        )
        (map-set latest-tdd
          location
          {
            cumulative-tdd: cumulative-tdd,
            last-update: burn-block-height,
            current-date: date,
            active-layer-thickness: active-layer,
            seasonal-peak-tdd: new-peak,
            year: (get year existing)
          }
        )
      )
    ;; Initialize if doesn't exist
    (map-set latest-tdd
      location
      {
        cumulative-tdd: cumulative-tdd,
        last-update: burn-block-height,
        current-date: date,
        active-layer-thickness: active-layer,
        seasonal-peak-tdd: cumulative-tdd,
        year: u2025
      }
    )
  )
)

;; Update climate metadata
(define-private (update-climate-metadata
    (location (string-ascii 100))
    (record-id uint)
    (tdd uint)
  )
  (match (map-get? location-climate location)
    metadata
      (let
        (
          (new-total (+ (get total-records metadata) u1))
          (new-max (if (> tdd (get max-recorded-tdd metadata)) tdd (get max-recorded-tdd metadata)))
        )
        (map-set location-climate
          location
          {
            first-record: (if (is-eq (get first-record metadata) u0) record-id (get first-record metadata)),
            last-record: record-id,
            total-records: new-total,
            average-annual-tdd: (get average-annual-tdd metadata),
            max-recorded-tdd: new-max,
            latitude: (get latitude metadata),
            longitude: (get longitude metadata),
            is-monitored: (get is-monitored metadata)
          }
        )
      )
    ;; Initialize if doesn't exist
    (map-set location-climate
      location
      {
        first-record: record-id,
        last-record: record-id,
        total-records: u1,
        average-annual-tdd: tdd,
        max-recorded-tdd: tdd,
        latitude: 0,
        longitude: 0,
        is-monitored: true
      }
    )
  )
)

;; Update monitor statistics
(define-private (update-monitor-stats (monitor principal) (location (string-ascii 100)))
  (match (map-get? monitor-stats monitor)
    stats
      (map-set monitor-stats
        monitor
        {
          total-submissions: (+ (get total-submissions stats) u1),
          last-submission: burn-block-height,
          locations-covered: (get locations-covered stats),
          accuracy-score: (get accuracy-score stats)
        }
      )
    ;; Initialize stats
    (map-set monitor-stats
      monitor
      {
        total-submissions: u1,
        last-submission: burn-block-height,
        locations-covered: u1,
        accuracy-score: u100
      }
    )
  )
)

;; Process single TDD submission for batch operations
(define-private (process-tdd-submission
    (location (string-ascii 100))
    (cumulative-tdd uint)
    (date uint)
    (daily-temp int)
  )
  (if (and (> date u0) (is-valid-temperature daily-temp))
    location
    ""
  )
)

