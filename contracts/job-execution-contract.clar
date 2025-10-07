;; Blockchain-based AI Compute Marketplace - Job Execution Contract
;; Smart contract to handle compute job submissions, payments, and results validation

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u400))
(define-constant ERR_JOB_NOT_FOUND (err u401))
(define-constant ERR_INVALID_JOB_DATA (err u402))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u403))
(define-constant ERR_JOB_NOT_ACTIVE (err u404))
(define-constant ERR_EXECUTION_FAILED (err u405))
(define-constant ERR_RESULTS_NOT_READY (err u406))
(define-constant ERR_DISPUTE_PERIOD_EXPIRED (err u407))
(define-constant MIN_JOB_PAYMENT u1000000) ;; 1 STX minimum
(define-constant ESCROW_PERIOD u1440) ;; 24 hours in blocks (assuming 1 minute blocks)
(define-constant DISPUTE_PERIOD u1440) ;; 24 hours dispute period
(define-constant PLATFORM_FEE_RATE u150) ;; 1.5% platform fee
(define-constant MAX_JOB_NAME_LENGTH u100)
(define-constant MAX_JOB_DESCRIPTION_LENGTH u500)

;; Job Status Types
(define-constant STATUS_PENDING "pending")
(define-constant STATUS_MATCHED "matched")
(define-constant STATUS_RUNNING "running")
(define-constant STATUS_COMPLETED "completed")
(define-constant STATUS_FAILED "failed")
(define-constant STATUS_DISPUTED "disputed")
(define-constant STATUS_CANCELLED "cancelled")

;; Data Variables
(define-data-var next-job-id uint u1)
(define-data-var total-jobs uint u0)
(define-data-var active-jobs-count uint u0)
(define-data-var total-volume uint u0)
(define-data-var platform-earnings uint u0)
(define-data-var execution-enabled bool true)

;; Data Maps
(define-map compute-jobs
  { job-id: uint }
  {
    requester: principal,
    provider: (optional principal),
    offer-id: (optional uint),
    job-name: (string-ascii 100),
    job-description: (string-ascii 500),
    requirements: {
      min-gpu-memory: uint,
      min-cpu-cores: uint,
      min-ram-gb: uint,
      max-price-per-hour: uint,
      estimated-duration: uint
    },
    payment-amount: uint,
    escrow-amount: uint,
    job-hash: (buff 32),
    results-hash: (optional (buff 32)),
    status: (string-ascii 20),
    created-at: uint,
    started-at: (optional uint),
    completed-at: (optional uint),
    deadline: uint
  }
)

(define-map job-executions
  { job-id: uint }
  {
    execution-logs: (string-ascii 1000),
    resource-usage: {
      cpu-hours: uint,
      gpu-hours: uint,
      memory-gb-hours: uint,
      storage-gb-used: uint
    },
    performance-metrics: {
      start-time: uint,
      end-time: uint,
      success-rate: uint,
      error-count: uint
    }
  }
)

(define-map escrow-payments
  { job-id: uint }
  {
    total-amount: uint,
    platform-fee: uint,
    provider-amount: uint,
    released-amount: uint,
    release-schedule: (list 5 { milestone: uint, amount: uint, released: bool })
  }
)

(define-map job-disputes
  { job-id: uint }
  {
    disputed-by: principal,
    dispute-reason: (string-ascii 300),
    created-at: uint,
    resolved: bool,
    resolution: (optional (string-ascii 200)),
    arbitrator: (optional principal)
  }
)

(define-map user-job-stats
  { user: principal }
  {
    jobs-requested: uint,
    jobs-provided: uint,
    total-spent: uint,
    total-earned: uint,
    reputation-score: uint
  }
)

(define-map job-matching-queue
  { queue-position: uint }
  { job-id: uint, priority-score: uint, created-at: uint }
)

;; Queue management
(define-data-var queue-head uint u0)
(define-data-var queue-tail uint u0)

;; Public Functions

;; Submit a new compute job
(define-public (submit-compute-job
  (job-name (string-ascii 100))
  (job-description (string-ascii 500))
  (min-gpu-memory uint)
  (min-cpu-cores uint)
  (min-ram-gb uint)
  (max-price-per-hour uint)
  (estimated-duration uint)
  (payment-amount uint)
  (job-hash (buff 32))
  (deadline uint)
)
  (let
    (
      (current-job-id (var-get next-job-id))
      (platform-fee (/ (* payment-amount PLATFORM_FEE_RATE) u10000))
      (escrow-amount (+ payment-amount platform-fee))
    )
    (asserts! (var-get execution-enabled) ERR_UNAUTHORIZED)
    (asserts! (>= payment-amount MIN_JOB_PAYMENT) ERR_INSUFFICIENT_PAYMENT)
    (asserts! (<= (len job-name) MAX_JOB_NAME_LENGTH) ERR_INVALID_JOB_DATA)
    (asserts! (<= (len job-description) MAX_JOB_DESCRIPTION_LENGTH) ERR_INVALID_JOB_DATA)
    (asserts! (> estimated-duration u0) ERR_INVALID_JOB_DATA)
    (asserts! (> deadline stacks-block-height) ERR_INVALID_JOB_DATA)
    
    ;; Transfer payment to escrow
    (try! (stx-transfer? escrow-amount tx-sender (as-contract tx-sender)))
    
    ;; Create job record
    (map-set compute-jobs
      { job-id: current-job-id }
      {
        requester: tx-sender,
        provider: none,
        offer-id: none,
        job-name: job-name,
        job-description: job-description,
        requirements: {
          min-gpu-memory: min-gpu-memory,
          min-cpu-cores: min-cpu-cores,
          min-ram-gb: min-ram-gb,
          max-price-per-hour: max-price-per-hour,
          estimated-duration: estimated-duration
        },
        payment-amount: payment-amount,
        escrow-amount: escrow-amount,
        job-hash: job-hash,
        results-hash: none,
        status: STATUS_PENDING,
        created-at: stacks-block-height,
        started-at: none,
        completed-at: none,
        deadline: deadline
      }
    )
    
    ;; Create escrow record
    (map-set escrow-payments
      { job-id: current-job-id }
      {
        total-amount: escrow-amount,
        platform-fee: platform-fee,
        provider-amount: payment-amount,
        released-amount: u0,
        release-schedule: (list
          { milestone: u25, amount: (/ payment-amount u4), released: false }
          { milestone: u50, amount: (/ payment-amount u4), released: false }
          { milestone: u75, amount: (/ payment-amount u4), released: false }
          { milestone: u100, amount: (/ payment-amount u4), released: false }
        )
      }
    )
    
    ;; Add to matching queue
    (let
      (
        (queue-pos (var-get queue-tail))
        (priority-score (calculate-priority-score payment-amount estimated-duration min-gpu-memory))
      )
      (map-set job-matching-queue
        { queue-position: queue-pos }
        { job-id: current-job-id, priority-score: priority-score, created-at: stacks-block-height }
      )
      (var-set queue-tail (+ queue-pos u1))
    )
    
    ;; Update user stats
    (let
      (
        (user-stats (default-to
          { jobs-requested: u0, jobs-provided: u0, total-spent: u0, total-earned: u0, reputation-score: u75 }
          (map-get? user-job-stats { user: tx-sender })))
      )
      (map-set user-job-stats
        { user: tx-sender }
        (merge user-stats {
          jobs-requested: (+ (get jobs-requested user-stats) u1),
          total-spent: (+ (get total-spent user-stats) escrow-amount)
        })
      )
    )
    
    ;; Update contract state
    (var-set next-job-id (+ current-job-id u1))
    (var-set total-jobs (+ (var-get total-jobs) u1))
    (var-set active-jobs-count (+ (var-get active-jobs-count) u1))
    (var-set total-volume (+ (var-get total-volume) payment-amount))
    
    (ok current-job-id)
  )
)

;; Accept and start job execution
(define-public (accept-job (job-id uint) (offer-id uint))
  (let
    (
      (job-data (unwrap! (map-get? compute-jobs { job-id: job-id }) ERR_JOB_NOT_FOUND))
    )
    (asserts! (is-eq (get status job-data) STATUS_PENDING) ERR_INVALID_JOB_DATA)
    (asserts! (> (get deadline job-data) stacks-block-height) ERR_INVALID_JOB_DATA)
    
    ;; Update job with provider info
    (map-set compute-jobs
      { job-id: job-id }
      (merge job-data {
        provider: (some tx-sender),
        offer-id: (some offer-id),
        status: STATUS_MATCHED,
        started-at: (some stacks-block-height)
      })
    )
    
    ;; Initialize execution tracking
    (map-set job-executions
      { job-id: job-id }
      {
        execution-logs: "",
        resource-usage: {
          cpu-hours: u0,
          gpu-hours: u0,
          memory-gb-hours: u0,
          storage-gb-used: u0
        },
        performance-metrics: {
          start-time: stacks-block-height,
          end-time: u0,
          success-rate: u0,
          error-count: u0
        }
      }
    )
    
    ;; Update provider stats
    (let
      (
        (provider-stats (default-to
          { jobs-requested: u0, jobs-provided: u0, total-spent: u0, total-earned: u0, reputation-score: u75 }
          (map-get? user-job-stats { user: tx-sender })))
      )
      (map-set user-job-stats
        { user: tx-sender }
        (merge provider-stats {
          jobs-provided: (+ (get jobs-provided provider-stats) u1)
        })
      )
    )
    
    (ok true)
  )
)

;; Submit job results
(define-public (submit-job-results (job-id uint) (results-hash (buff 32)) (execution-logs (string-ascii 1000)))
  (let
    (
      (job-data (unwrap! (map-get? compute-jobs { job-id: job-id }) ERR_JOB_NOT_FOUND))
    )
    (asserts! (is-eq (some tx-sender) (get provider job-data)) ERR_UNAUTHORIZED)
    (asserts! (or (is-eq (get status job-data) STATUS_MATCHED) (is-eq (get status job-data) STATUS_RUNNING)) ERR_JOB_NOT_ACTIVE)
    
    ;; Update job with results
    (map-set compute-jobs
      { job-id: job-id }
      (merge job-data {
        results-hash: (some results-hash),
        status: STATUS_COMPLETED,
        completed-at: (some stacks-block-height)
      })
    )
    
    ;; Update execution logs
    (let
      (
        (execution-data (unwrap! (map-get? job-executions { job-id: job-id }) ERR_JOB_NOT_FOUND))
      )
      (map-set job-executions
        { job-id: job-id }
        (merge execution-data {
          execution-logs: execution-logs,
          performance-metrics: (merge (get performance-metrics execution-data) {
            end-time: stacks-block-height,
            success-rate: u100
          })
        })
      )
    )
    
    ;; Auto-release payment after completion
    (try! (release-escrow-payment job-id u100))
    
    (ok true)
  )
)

;; Release escrow payment based on milestone
(define-public (release-escrow-payment (job-id uint) (milestone uint))
  (let
    (
      (job-data (unwrap! (map-get? compute-jobs { job-id: job-id }) ERR_JOB_NOT_FOUND))
      (escrow-data (unwrap! (map-get? escrow-payments { job-id: job-id }) ERR_JOB_NOT_FOUND))
      (provider (unwrap! (get provider job-data) ERR_UNAUTHORIZED))
    )
    (asserts! (or (is-eq tx-sender (get requester job-data)) (is-eq (get status job-data) STATUS_COMPLETED)) ERR_UNAUTHORIZED)
    (asserts! (<= milestone u100) ERR_INVALID_JOB_DATA)
    
    ;; Calculate release amount based on milestone
    (let
      (
        (release-amount (calculate-milestone-payment escrow-data milestone))
      )
      (if (> release-amount u0)
        (begin
          ;; Transfer payment to provider
          (try! (as-contract (stx-transfer? release-amount tx-sender provider)))
          
          ;; Transfer platform fee
          (let
            (
              (platform-fee-portion (/ (* (get platform-fee escrow-data) milestone) u100))
            )
            (var-set platform-earnings (+ (var-get platform-earnings) platform-fee-portion))
          )
          
          ;; Update escrow record
          (map-set escrow-payments
            { job-id: job-id }
            (merge escrow-data {
              released-amount: (+ (get released-amount escrow-data) release-amount)
            })
          )
          
          ;; Update provider earnings
          (let
            (
              (provider-stats (default-to
                { jobs-requested: u0, jobs-provided: u0, total-spent: u0, total-earned: u0, reputation-score: u75 }
                (map-get? user-job-stats { user: provider })))
            )
            (map-set user-job-stats
              { user: provider }
              (merge provider-stats {
                total-earned: (+ (get total-earned provider-stats) release-amount)
              })
            )
          )
        )
        true
      )
    )
    
    ;; If job completed, reduce active jobs count
    (if (is-eq milestone u100)
      (var-set active-jobs-count (- (var-get active-jobs-count) u1))
      true
    )
    
    (ok true)
  )
)

;; Cancel job (only if not started)
(define-public (cancel-job (job-id uint))
  (let
    (
      (job-data (unwrap! (map-get? compute-jobs { job-id: job-id }) ERR_JOB_NOT_FOUND))
      (escrow-data (unwrap! (map-get? escrow-payments { job-id: job-id }) ERR_JOB_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get requester job-data)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status job-data) STATUS_PENDING) ERR_INVALID_JOB_DATA)
    
    ;; Refund escrow amount
    (try! (as-contract (stx-transfer? (get total-amount escrow-data) tx-sender (get requester job-data))))
    
    ;; Update job status
    (map-set compute-jobs
      { job-id: job-id }
      (merge job-data { status: STATUS_CANCELLED })
    )
    
    ;; Update active jobs count
    (var-set active-jobs-count (- (var-get active-jobs-count) u1))
    
    (ok (get total-amount escrow-data))
  )
)

;; Read-only Functions

;; Get job details
(define-read-only (get-compute-job (job-id uint))
  (map-get? compute-jobs { job-id: job-id })
)

;; Get job execution details
(define-read-only (get-job-execution (job-id uint))
  (map-get? job-executions { job-id: job-id })
)

;; Get escrow payment details
(define-read-only (get-escrow-payment (job-id uint))
  (map-get? escrow-payments { job-id: job-id })
)

;; Get user job statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-job-stats { user: user })
)

;; Get total jobs count
(define-read-only (get-total-jobs)
  (var-get total-jobs)
)

;; Get active jobs count
(define-read-only (get-active-jobs-count)
  (var-get active-jobs-count)
)

;; Get platform earnings
(define-read-only (get-platform-earnings)
  (var-get platform-earnings)
)

;; Get total volume processed
(define-read-only (get-total-volume)
  (var-get total-volume)
)

;; Check if execution is enabled
(define-read-only (is-execution-enabled)
  (var-get execution-enabled)
)

;; Get next job ID
(define-read-only (get-next-job-id)
  (var-get next-job-id)
)

;; Private Functions

;; Calculate priority score for job matching
(define-private (calculate-priority-score (payment uint) (duration uint) (gpu-memory uint))
  (+ 
    (/ payment u1000000) ;; Payment in STX
    (/ u1000000 duration) ;; Inverse of duration for faster jobs
    (/ gpu-memory u10) ;; GPU memory requirement
  )
)

;; Calculate milestone payment amount
(define-private (calculate-milestone-payment (escrow-data (tuple 
  (total-amount uint) (platform-fee uint) (provider-amount uint) 
  (released-amount uint) (release-schedule (list 5 { milestone: uint, amount: uint, released: bool }))
)) (milestone uint))
  (let
    (
      (milestone-amount (/ (* (get provider-amount escrow-data) milestone) u100))
    )
    (if (> milestone-amount (get released-amount escrow-data))
      (- milestone-amount (get released-amount escrow-data))
      u0
    )
  )
)

