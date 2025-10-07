;; Blockchain-based AI Compute Marketplace - Compute Offer Registry
;; Smart contract to list available compute resources and prices

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u300))
(define-constant ERR_OFFER_NOT_FOUND (err u301))
(define-constant ERR_OFFER_ALREADY_EXISTS (err u302))
(define-constant ERR_INVALID_OFFER_DATA (err u303))
(define-constant ERR_INSUFFICIENT_STAKE (err u304))
(define-constant ERR_OFFER_NOT_AVAILABLE (err u305))
(define-constant ERR_RESERVATION_FAILED (err u306))
(define-constant MIN_STAKE_AMOUNT u5000000) ;; 5 STX minimum stake
(define-constant PLATFORM_FEE_RATE u200) ;; 2% platform fee
(define-constant MAX_DESCRIPTION_LENGTH u300)
(define-constant MAX_LOCATION_LENGTH u50)
(define-constant MAX_GPU_MODEL_LENGTH u50)

;; GPU Types
(define-constant GPU_TYPE_NVIDIA_RTX_4090 "RTX-4090")
(define-constant GPU_TYPE_NVIDIA_RTX_3090 "RTX-3090")
(define-constant GPU_TYPE_NVIDIA_V100 "V100")
(define-constant GPU_TYPE_NVIDIA_A100 "A100")
(define-constant GPU_TYPE_NVIDIA_H100 "H100")

;; Data Variables
(define-data-var next-offer-id uint u1)
(define-data-var total-offers uint u0)
(define-data-var total-active-offers uint u0)
(define-data-var platform-revenue uint u0)
(define-data-var registry-enabled bool true)

;; Data Maps
(define-map compute-offers
  { offer-id: uint }
  {
    provider: principal,
    gpu-model: (string-ascii 50),
    gpu-count: uint,
    gpu-memory: uint, ;; in GB
    cpu-cores: uint,
    ram-gb: uint,
    storage-gb: uint,
    bandwidth-mbps: uint,
    price-per-hour: uint, ;; in micro-STX
    price-per-job: uint, ;; in micro-STX
    availability-start: uint,
    availability-end: uint,
    location: (string-ascii 50),
    description: (string-ascii 300),
    is-available: bool,
    stake-amount: uint,
    created-at: uint,
    updated-at: uint,
    total-jobs-completed: uint,
    average-rating: uint, ;; out of 100
    uptime-percentage: uint
  }
)

(define-map provider-offers
  { provider: principal }
  { offer-ids: (list 50 uint), total-stake: uint, reputation-score: uint }
)

(define-map offer-reservations
  { offer-id: uint, user: principal }
  {
    reserved-at: uint,
    duration: uint,
    total-cost: uint,
    is-active: bool,
    job-hash: (buff 32)
  }
)

(define-map provider-performance
  { provider: principal }
  {
    total-jobs: uint,
    successful-jobs: uint,
    failed-jobs: uint,
    total-uptime: uint,
    total-earnings: uint,
    last-activity: uint
  }
)

(define-map gpu-benchmarks
  { gpu-model: (string-ascii 50) }
  {
    compute-score: uint,
    memory-bandwidth: uint,
    power-consumption: uint,
    thermal-rating: uint
  }
)

(define-map location-stats
  { location: (string-ascii 50) }
  { provider-count: uint, average-price: uint, total-offers: uint }
)

;; Public Functions

;; Register a new compute offer
(define-public (register-compute-offer
  (gpu-model (string-ascii 50))
  (gpu-count uint)
  (gpu-memory uint)
  (cpu-cores uint)
  (ram-gb uint)
  (storage-gb uint)
  (bandwidth-mbps uint)
  (price-per-hour uint)
  (price-per-job uint)
  (availability-start uint)
  (availability-end uint)
  (location (string-ascii 50))
  (description (string-ascii 300))
  (stake-amount uint)
)
  (let
    (
      (current-offer-id (var-get next-offer-id))
    )
    (asserts! (var-get registry-enabled) ERR_UNAUTHORIZED)
    (asserts! (>= stake-amount MIN_STAKE_AMOUNT) ERR_INSUFFICIENT_STAKE)
    (asserts! (> gpu-count u0) ERR_INVALID_OFFER_DATA)
    (asserts! (> gpu-memory u0) ERR_INVALID_OFFER_DATA)
    (asserts! (or (> price-per-hour u0) (> price-per-job u0)) ERR_INVALID_OFFER_DATA)
    (asserts! (> availability-end availability-start) ERR_INVALID_OFFER_DATA)
    (asserts! (<= (len description) MAX_DESCRIPTION_LENGTH) ERR_INVALID_OFFER_DATA)
    (asserts! (<= (len location) MAX_LOCATION_LENGTH) ERR_INVALID_OFFER_DATA)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Create offer record
    (map-set compute-offers
      { offer-id: current-offer-id }
      {
        provider: tx-sender,
        gpu-model: gpu-model,
        gpu-count: gpu-count,
        gpu-memory: gpu-memory,
        cpu-cores: cpu-cores,
        ram-gb: ram-gb,
        storage-gb: storage-gb,
        bandwidth-mbps: bandwidth-mbps,
        price-per-hour: price-per-hour,
        price-per-job: price-per-job,
        availability-start: availability-start,
        availability-end: availability-end,
        location: location,
        description: description,
        is-available: true,
        stake-amount: stake-amount,
        created-at: stacks-block-height,
        updated-at: stacks-block-height,
        total-jobs-completed: u0,
        average-rating: u75, ;; Default rating
        uptime-percentage: u95 ;; Default uptime
      }
    )
    
    ;; Update provider offers
    (let
      (
        (provider-data (default-to
          { offer-ids: (list), total-stake: u0, reputation-score: u75 }
          (map-get? provider-offers { provider: tx-sender })))
      )
      (map-set provider-offers
        { provider: tx-sender }
        {
          offer-ids: (unwrap-panic (as-max-len?
            (append (get offer-ids provider-data) current-offer-id) u50)),
          total-stake: (+ (get total-stake provider-data) stake-amount),
          reputation-score: (get reputation-score provider-data)
        }
      )
    )
    
    ;; Initialize provider performance
    (let
      (
        (existing-performance (map-get? provider-performance { provider: tx-sender }))
      )
      (if (is-none existing-performance)
        (map-set provider-performance
          { provider: tx-sender }
          {
            total-jobs: u0,
            successful-jobs: u0,
            failed-jobs: u0,
            total-uptime: u0,
            total-earnings: u0,
            last-activity: stacks-block-height
          }
        )
        true
      )
    )
    
    ;; Update location stats
    (let
      (
        (location-data (default-to
          { provider-count: u0, average-price: u0, total-offers: u0 }
          (map-get? location-stats { location: location })))
      )
      (map-set location-stats
        { location: location }
        {
          provider-count: (+ (get provider-count location-data) u1),
          average-price: (calculate-average-price (get average-price location-data) price-per-hour (get total-offers location-data)),
          total-offers: (+ (get total-offers location-data) u1)
        }
      )
    )
    
    ;; Update contract state
    (var-set next-offer-id (+ current-offer-id u1))
    (var-set total-offers (+ (var-get total-offers) u1))
    (var-set total-active-offers (+ (var-get total-active-offers) u1))
    
    (ok current-offer-id)
  )
)

;; Update compute offer details
(define-public (update-compute-offer
  (offer-id uint)
  (price-per-hour uint)
  (price-per-job uint)
  (availability-start uint)
  (availability-end uint)
  (description (string-ascii 300))
)
  (let
    (
      (offer-data (unwrap! (map-get? compute-offers { offer-id: offer-id }) ERR_OFFER_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get provider offer-data)) ERR_UNAUTHORIZED)
    (asserts! (or (> price-per-hour u0) (> price-per-job u0)) ERR_INVALID_OFFER_DATA)
    (asserts! (> availability-end availability-start) ERR_INVALID_OFFER_DATA)
    (asserts! (<= (len description) MAX_DESCRIPTION_LENGTH) ERR_INVALID_OFFER_DATA)
    
    (map-set compute-offers
      { offer-id: offer-id }
      (merge offer-data {
        price-per-hour: price-per-hour,
        price-per-job: price-per-job,
        availability-start: availability-start,
        availability-end: availability-end,
        description: description,
        updated-at: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Toggle offer availability
(define-public (toggle-offer-availability (offer-id uint))
  (let
    (
      (offer-data (unwrap! (map-get? compute-offers { offer-id: offer-id }) ERR_OFFER_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get provider offer-data)) ERR_UNAUTHORIZED)
    
    (let
      (
        (new-availability (not (get is-available offer-data)))
      )
      (map-set compute-offers
        { offer-id: offer-id }
        (merge offer-data {
          is-available: new-availability,
          updated-at: stacks-block-height
        })
      )
      
      ;; Update active offers count
      (if new-availability
        (var-set total-active-offers (+ (var-get total-active-offers) u1))
        (var-set total-active-offers (- (var-get total-active-offers) u1))
      )
      
      (ok new-availability)
    )
  )
)

;; Reserve compute resources
(define-public (reserve-compute-resources 
  (offer-id uint) 
  (duration uint) 
  (job-hash (buff 32))
)
  (let
    (
      (offer-data (unwrap! (map-get? compute-offers { offer-id: offer-id }) ERR_OFFER_NOT_FOUND))
      (total-cost (calculate-reservation-cost offer-data duration))
      (platform-fee (/ (* total-cost PLATFORM_FEE_RATE) u10000))
      (provider-payment (- total-cost platform-fee))
    )
    (asserts! (get is-available offer-data) ERR_OFFER_NOT_AVAILABLE)
    (asserts! (> duration u0) ERR_INVALID_OFFER_DATA)
    (asserts! (is-none (map-get? offer-reservations { offer-id: offer-id, user: tx-sender })) ERR_RESERVATION_FAILED)
    
    ;; Transfer payment to provider
    (try! (stx-transfer? provider-payment tx-sender (get provider offer-data)))
    
    ;; Transfer platform fee to contract
    (try! (stx-transfer? platform-fee tx-sender (as-contract tx-sender)))
    
    ;; Create reservation
    (map-set offer-reservations
      { offer-id: offer-id, user: tx-sender }
      {
        reserved-at: stacks-block-height,
        duration: duration,
        total-cost: total-cost,
        is-active: true,
        job-hash: job-hash
      }
    )
    
    ;; Update platform revenue
    (var-set platform-revenue (+ (var-get platform-revenue) platform-fee))
    
    ;; Update provider earnings
    (let
      (
        (performance-data (default-to
          { total-jobs: u0, successful-jobs: u0, failed-jobs: u0, total-uptime: u0, total-earnings: u0, last-activity: u0 }
          (map-get? provider-performance { provider: (get provider offer-data) })))
      )
      (map-set provider-performance
        { provider: (get provider offer-data) }
        (merge performance-data {
          total-earnings: (+ (get total-earnings performance-data) provider-payment),
          last-activity: stacks-block-height
        })
      )
    )
    
    (ok total-cost)
  )
)

;; Update provider performance after job completion
(define-public (update-job-performance 
  (offer-id uint) 
  (was-successful bool) 
  (rating uint)
  (uptime-percentage uint)
)
  (let
    (
      (offer-data (unwrap! (map-get? compute-offers { offer-id: offer-id }) ERR_OFFER_NOT_FOUND))
      (reservation (unwrap! (map-get? offer-reservations { offer-id: offer-id, user: tx-sender }) ERR_RESERVATION_FAILED))
    )
    (asserts! (get is-active reservation) ERR_UNAUTHORIZED)
    (asserts! (<= rating u100) ERR_INVALID_OFFER_DATA)
    (asserts! (<= uptime-percentage u100) ERR_INVALID_OFFER_DATA)
    
    ;; Update offer statistics
    (let
      (
        (current-total-jobs (get total-jobs-completed offer-data))
        (current-rating (get average-rating offer-data))
        (new-rating (/ (+ (* current-rating current-total-jobs) rating) (+ current-total-jobs u1)))
      )
      (map-set compute-offers
        { offer-id: offer-id }
        (merge offer-data {
          total-jobs-completed: (+ current-total-jobs u1),
          average-rating: new-rating,
          uptime-percentage: uptime-percentage,
          updated-at: stacks-block-height
        })
      )
    )
    
    ;; Update provider performance
    (let
      (
        (performance-data (unwrap! (map-get? provider-performance { provider: (get provider offer-data) }) ERR_UNAUTHORIZED))
      )
      (map-set provider-performance
        { provider: (get provider offer-data) }
        (merge performance-data {
          total-jobs: (+ (get total-jobs performance-data) u1),
          successful-jobs: (if was-successful (+ (get successful-jobs performance-data) u1) (get successful-jobs performance-data)),
          failed-jobs: (if was-successful (get failed-jobs performance-data) (+ (get failed-jobs performance-data) u1)),
          last-activity: stacks-block-height
        })
      )
    )
    
    ;; Deactivate reservation
    (map-set offer-reservations
      { offer-id: offer-id, user: tx-sender }
      (merge reservation { is-active: false })
    )
    
    (ok true)
  )
)

;; Withdraw stake (only if no active reservations)
(define-public (withdraw-stake (offer-id uint))
  (let
    (
      (offer-data (unwrap! (map-get? compute-offers { offer-id: offer-id }) ERR_OFFER_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get provider offer-data)) ERR_UNAUTHORIZED)
    (asserts! (not (get is-available offer-data)) ERR_OFFER_NOT_AVAILABLE)
    
    ;; Transfer stake back to provider
    (try! (as-contract (stx-transfer? (get stake-amount offer-data) tx-sender (get provider offer-data))))
    
    ;; Update offer to indicate stake withdrawn
    (map-set compute-offers
      { offer-id: offer-id }
      (merge offer-data {
        stake-amount: u0,
        is-available: false,
        updated-at: stacks-block-height
      })
    )
    
    ;; Update provider total stake
    (let
      (
        (provider-data (unwrap! (map-get? provider-offers { provider: tx-sender }) ERR_UNAUTHORIZED))
      )
      (map-set provider-offers
        { provider: tx-sender }
        (merge provider-data {
          total-stake: (- (get total-stake provider-data) (get stake-amount offer-data))
        })
      )
    )
    
    (ok (get stake-amount offer-data))
  )
)

;; Read-only Functions

;; Get compute offer details
(define-read-only (get-compute-offer (offer-id uint))
  (map-get? compute-offers { offer-id: offer-id })
)

;; Get provider offers
(define-read-only (get-provider-offers (provider principal))
  (map-get? provider-offers { provider: provider })
)

;; Get provider performance
(define-read-only (get-provider-performance (provider principal))
  (map-get? provider-performance { provider: provider })
)

;; Get offer reservation
(define-read-only (get-offer-reservation (offer-id uint) (user principal))
  (map-get? offer-reservations { offer-id: offer-id, user: user })
)

;; Get GPU benchmark
(define-read-only (get-gpu-benchmark (gpu-model (string-ascii 50)))
  (map-get? gpu-benchmarks { gpu-model: gpu-model })
)

;; Get location statistics
(define-read-only (get-location-stats (location (string-ascii 50)))
  (map-get? location-stats { location: location })
)

;; Get total offers count
(define-read-only (get-total-offers)
  (var-get total-offers)
)

;; Get active offers count
(define-read-only (get-active-offers-count)
  (var-get total-active-offers)
)

;; Get platform revenue
(define-read-only (get-platform-revenue)
  (var-get platform-revenue)
)

;; Check if offer is available
(define-read-only (is-offer-available (offer-id uint))
  (match (map-get? compute-offers { offer-id: offer-id })
    offer-data
      (and
        (get is-available offer-data)
        (> (get availability-end offer-data) stacks-block-height)
        (< stacks-block-height (get availability-end offer-data))
      )
    false
  )
)

;; Get next offer ID
(define-read-only (get-next-offer-id)
  (var-get next-offer-id)
)

;; Check if registry is enabled
(define-read-only (is-registry-enabled)
  (var-get registry-enabled)
)

;; Private Functions

;; Calculate average price for location
(define-private (calculate-average-price (current-avg uint) (new-price uint) (total-count uint))
  (if (is-eq total-count u0)
    new-price
    (/ (+ (* current-avg total-count) new-price) (+ total-count u1))
  )
)

;; Calculate reservation cost based on duration and pricing model
(define-private (calculate-reservation-cost (offer-data (tuple 
  (provider principal) (gpu-model (string-ascii 50)) (gpu-count uint) (gpu-memory uint) 
  (cpu-cores uint) (ram-gb uint) (storage-gb uint) (bandwidth-mbps uint) 
  (price-per-hour uint) (price-per-job uint) (availability-start uint) 
  (availability-end uint) (location (string-ascii 50)) (description (string-ascii 300)) 
  (is-available bool) (stake-amount uint) (created-at uint) (updated-at uint) 
  (total-jobs-completed uint) (average-rating uint) (uptime-percentage uint)
)) (duration uint))
  (if (> (get price-per-hour offer-data) u0)
    (* (get price-per-hour offer-data) duration)
    (get price-per-job offer-data)
  )
)

;; Validate GPU specifications
(define-private (is-valid-gpu-specs (gpu-model (string-ascii 50)) (gpu-memory uint) (gpu-count uint))
  (and
    (> gpu-count u0)
    (> gpu-memory u0)
    (<= (len gpu-model) MAX_GPU_MODEL_LENGTH)
  )
)

