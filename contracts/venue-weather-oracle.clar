;; venue-weather-oracle
;; Localized weather data and field condition monitoring for sports event risk assessment

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-VENUE-NOT-FOUND (err u101))
(define-constant ERR-INVALID-WEATHER-DATA (err u102))
(define-constant ERR-DATA-TOO-OLD (err u103))
(define-constant ERR-THRESHOLD-INVALID (err u104))
(define-constant ERR-ALREADY-EXISTS (err u105))

;; Contract owner and operators
(define-constant CONTRACT-OWNER tx-sender)
(define-data-var oracle-operators (list 10 principal) (list))

;; Weather data structure
(define-map weather-data
  { venue-id: (string-ascii 50), timestamp: uint }
  {
    temperature: int,        ;; Temperature in celsius * 10 (e.g., 250 = 25.0C)
    precipitation: uint,     ;; Precipitation in mm * 10
    wind-speed: uint,        ;; Wind speed in km/h * 10
    visibility: uint,        ;; Visibility in meters
    humidity: uint,          ;; Humidity percentage
    pressure: uint,          ;; Atmospheric pressure in hPa
    reporter: principal
  }
)

;; Venue information and thresholds
(define-map venues
  (string-ascii 50)  ;; venue-id
  {
    name: (string-ascii 100),
    location: (string-ascii 200),
    sport-type: (string-ascii 30),
    capacity: uint,
    is-active: bool,
    created-by: principal,
    created-at: uint
  }
)

;; Weather thresholds for different conditions
(define-map venue-thresholds
  (string-ascii 50)  ;; venue-id
  {
    max-wind-speed: uint,        ;; Maximum safe wind speed
    min-visibility: uint,        ;; Minimum required visibility
    max-precipitation: uint,     ;; Maximum acceptable precipitation
    min-temperature: int,        ;; Minimum playable temperature
    max-temperature: int,        ;; Maximum playable temperature
    critical-conditions: uint    ;; Bitmask for critical weather conditions
  }
)

;; Field condition status
(define-map field-conditions
  { venue-id: (string-ascii 50), date: uint }
  {
    condition-status: uint,  ;; 0=unplayable, 1=marginal, 2=playable
    surface-quality: uint,   ;; 0-10 scale
    drainage-status: uint,   ;; 0=poor, 1=fair, 2=excellent
    last-inspection: uint,   ;; timestamp
    inspector: principal,
    notes: (string-ascii 500)
  }
)

;; Historical weather patterns for risk assessment
(define-map weather-history
  { venue-id: (string-ascii 50), month: uint, day: uint }
  {
    avg-temperature: int,
    avg-precipitation: uint,
    avg-wind-speed: uint,
    risk-score: uint,        ;; 0-100 risk assessment score
    sample-count: uint
  }
)

;; Current data validity period (24 hours in seconds)
(define-constant DATA-VALIDITY-PERIOD u86400)

;; Weather condition types for bitmask
(define-constant CONDITION-RAIN u1)
(define-constant CONDITION-SNOW u2)
(define-constant CONDITION-WIND u4)
(define-constant CONDITION-FOG u8)
(define-constant CONDITION-STORM u16)

;; Field condition constants
(define-constant FIELD-UNPLAYABLE u0)
(define-constant FIELD-MARGINAL u1)
(define-constant FIELD-PLAYABLE u2)

;; Helper function to check if caller is authorized operator
(define-private (is-authorized-operator (caller principal))
  (or (is-eq caller CONTRACT-OWNER)
      (is-some (index-of (var-get oracle-operators) caller))))

;; Helper function to validate weather data
(define-private (is-valid-weather-data (temp int) (precip uint) (wind uint) (vis uint) (hum uint))
  (and
    (and (>= temp -500) (<= temp 600))     ;; -50C to 60C
    (<= precip u10000)                     ;; Max 1000mm precipitation
    (<= wind u3000)                        ;; Max 300 km/h wind
    (and (>= vis u0) (<= vis u50000))      ;; 0 to 50km visibility
    (<= hum u100)))                        ;; 0-100% humidity

;; Helper function to calculate risk score based on weather conditions
(define-private (calculate-risk-score (venue-id (string-ascii 50)) (temp int) (precip uint) (wind uint) (vis uint))
  (let ((thresholds (unwrap! (map-get? venue-thresholds venue-id) u50)))
    (let (
      (temp-risk (if (or (< temp (get min-temperature thresholds)) (> temp (get max-temperature thresholds))) u25 u0))
      (wind-risk (if (> wind (get max-wind-speed thresholds)) u30 u0))
      (precip-risk (if (> precip (get max-precipitation thresholds)) u25 u0))
      (vis-risk (if (< vis (get min-visibility thresholds)) u20 u0))
    )
    (+ temp-risk wind-risk precip-risk vis-risk))))

;; Add authorized weather data operator
(define-public (add-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (let ((current-operators (var-get oracle-operators)))
      (asserts! (< (len current-operators) u10) ERR-ALREADY-EXISTS)
      (asserts! (is-none (index-of current-operators operator)) ERR-ALREADY-EXISTS)
      (var-set oracle-operators (unwrap! (as-max-len? (append current-operators operator) u10) ERR-ALREADY-EXISTS))
      (ok true))))

;; Remove weather data operator
(define-public (remove-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (let ((current-operators (var-get oracle-operators)))
      (var-set oracle-operators (filter is-not-target current-operators))
      (ok true)))
  )

(define-private (is-not-target (item principal))
  (not (is-eq item (unwrap-panic (element-at (var-get oracle-operators) u0)))))

;; Register new venue with weather monitoring
(define-public (register-venue 
  (venue-id (string-ascii 50))
  (name (string-ascii 100))
  (location (string-ascii 200))
  (sport-type (string-ascii 30))
  (capacity uint))
  (begin
    (asserts! (is-none (map-get? venues venue-id)) ERR-ALREADY-EXISTS)
    (map-set venues venue-id {
      name: name,
      location: location,
      sport-type: sport-type,
      capacity: capacity,
      is-active: true,
      created-by: tx-sender,
      created-at: stacks-block-height
    })
    (ok venue-id)))

;; Set weather thresholds for venue
(define-public (set-venue-thresholds
  (venue-id (string-ascii 50))
  (max-wind uint) (min-vis uint) (max-precip uint)
  (min-temp int) (max-temp int) (conditions uint))
  (begin
    (asserts! (is-some (map-get? venues venue-id)) ERR-VENUE-NOT-FOUND)
    (asserts! (and (> max-wind u0) (> min-vis u0) (< min-temp max-temp)) ERR-THRESHOLD-INVALID)
    (map-set venue-thresholds venue-id {
      max-wind-speed: max-wind,
      min-visibility: min-vis,
      max-precipitation: max-precip,
      min-temperature: min-temp,
      max-temperature: max-temp,
      critical-conditions: conditions
    })
    (ok true)))

;; Submit weather data for venue
(define-public (submit-weather-data
  (venue-id (string-ascii 50))
  (temperature int) (precipitation uint) (wind-speed uint)
  (visibility uint) (humidity uint) (pressure uint))
  (begin
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? venues venue-id)) ERR-VENUE-NOT-FOUND)
    (asserts! (is-valid-weather-data temperature precipitation wind-speed visibility humidity) ERR-INVALID-WEATHER-DATA)
    (map-set weather-data { venue-id: venue-id, timestamp: stacks-block-height } {
      temperature: temperature,
      precipitation: precipitation,
      wind-speed: wind-speed,
      visibility: visibility,
      humidity: humidity,
      pressure: pressure,
      reporter: tx-sender
    })
    (ok stacks-block-height)))

;; Update field condition status
(define-public (update-field-condition
  (venue-id (string-ascii 50))
  (condition uint) (surface-quality uint) (drainage uint)
  (notes (string-ascii 500)))
  (begin
    (asserts! (is-authorized-operator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? venues venue-id)) ERR-VENUE-NOT-FOUND)
    (asserts! (<= condition u2) ERR-INVALID-WEATHER-DATA)
    (asserts! (and (<= surface-quality u10) (<= drainage u2)) ERR-INVALID-WEATHER-DATA)
    (map-set field-conditions { venue-id: venue-id, date: stacks-block-height } {
      condition-status: condition,
      surface-quality: surface-quality,
      drainage-status: drainage,
      last-inspection: stacks-block-height,
      inspector: tx-sender,
      notes: notes
    })
    (ok true)))

;; Get current weather data for venue
(define-read-only (get-current-weather (venue-id (string-ascii 50)))
  (map-get? weather-data { venue-id: venue-id, timestamp: stacks-block-height }))

;; Get venue information
(define-read-only (get-venue-info (venue-id (string-ascii 50)))
  (map-get? venues venue-id))

;; Get venue weather thresholds
(define-read-only (get-venue-thresholds (venue-id (string-ascii 50)))
  (map-get? venue-thresholds venue-id))

;; Get field condition status
(define-read-only (get-field-condition (venue-id (string-ascii 50)) (date uint))
  (map-get? field-conditions { venue-id: venue-id, date: date }))

;; Check if weather conditions are playable
(define-read-only (is-weather-playable (venue-id (string-ascii 50)) (timestamp uint))
  (match (map-get? weather-data { venue-id: venue-id, timestamp: timestamp })
    weather-info
      (match (map-get? venue-thresholds venue-id)
        thresholds
          (let (
            (temp-ok (and (>= (get temperature weather-info) (get min-temperature thresholds))
                         (<= (get temperature weather-info) (get max-temperature thresholds))))
            (wind-ok (<= (get wind-speed weather-info) (get max-wind-speed thresholds)))
            (precip-ok (<= (get precipitation weather-info) (get max-precipitation thresholds)))
            (vis-ok (>= (get visibility weather-info) (get min-visibility thresholds)))
          )
          (ok (and temp-ok wind-ok precip-ok vis-ok)))
        (err ERR-VENUE-NOT-FOUND))
    (err ERR-INVALID-WEATHER-DATA)))

;; Calculate current risk assessment
(define-read-only (get-risk-assessment (venue-id (string-ascii 50)) (timestamp uint))
  (match (map-get? weather-data { venue-id: venue-id, timestamp: timestamp })
    weather-info
      (ok (calculate-risk-score venue-id 
                               (get temperature weather-info)
                               (get precipitation weather-info)
                               (get wind-speed weather-info)
                               (get visibility weather-info)))
    (err ERR-INVALID-WEATHER-DATA)))

;; Get list of authorized operators
(define-read-only (get-operators)
  (var-get oracle-operators))

;; Check if data is recent and valid
(define-read-only (is-data-fresh (venue-id (string-ascii 50)) (timestamp uint))
  (let ((time-diff (- stacks-block-height timestamp)))
    (<= time-diff DATA-VALIDITY-PERIOD)))

