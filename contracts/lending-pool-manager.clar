;; Decentralized Lending Protocol - Lending Pool Manager Contract
;; Automated lending platform with collateral management and dynamic interest rates

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-insufficient-collateral (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-liquidation-not-allowed (err u105))
(define-constant err-pool-not-found (err u106))
(define-constant err-invalid-amount (err u107))

;; Collateral parameters (in basis points)
(define-constant min-collateral-ratio u15000) ;; 150%
(define-constant liquidation-threshold u12500) ;; 125%
(define-constant liquidation-penalty u1000) ;; 10%

;; Data Variables
(define-data-var pool-counter uint u0)
(define-data-var loan-counter uint u0)

;; Data Maps

;; Lending pools
(define-map pools
  uint
  {
    pool-name: (string-ascii 50),
    total-supplied: uint,
    total-borrowed: uint,
    base-rate: uint,
    created-at: uint,
    is-active: bool
  }
)

;; User positions in pools
(define-map user-positions
  { user: principal, pool-id: uint }
  {
    supplied: uint,
    supplied-at: uint,
    interest-earned: uint
  }
)

;; Loans
(define-map loans
  uint
  {
    borrower: principal,
    pool-id: uint,
    collateral-amount: uint,
    borrowed-amount: uint,
    interest-rate: uint,
    borrowed-at: uint,
    last-update: uint,
    is-active: bool
  }
)

;; Collateral deposits
(define-map collateral
  { user: principal, loan-id: uint }
  {
    amount: uint,
    deposited-at: uint
  }
)

;; Private Functions

(define-private (increment-pool-counter)
  (let ((current (var-get pool-counter)))
    (var-set pool-counter (+ current u1))
    current
  )
)

(define-private (increment-loan-counter)
  (let ((current (var-get loan-counter)))
    (var-set loan-counter (+ current u1))
    current
  )
)

(define-private (calculate-utilization-rate (pool-id uint))
  (match (map-get? pools pool-id)
    pool
      (if (is-eq (get total-supplied pool) u0)
        u0
        (/ (* (get total-borrowed pool) u10000) (get total-supplied pool))
      )
    u0
  )
)

(define-private (calculate-interest-rate (pool-id uint))
  (let (
    (utilization (calculate-utilization-rate pool-id))
    (base-rate (default-to u200 (get base-rate (map-get? pools pool-id))))
  )
    (+ base-rate (/ (* utilization u50) u10000))
  )
)

(define-private (calculate-collateral-ratio (collateral-amt uint) (borrowed-amt uint))
  (if (is-eq borrowed-amt u0)
    u100000
    (/ (* collateral-amt u10000) borrowed-amt)
  )
)

;; Public Functions

;; Create a new lending pool
(define-public (create-pool (pool-name (string-ascii 50)) (base-rate uint))
  (let ((pool-id (increment-pool-counter)))
    (if (not (is-eq tx-sender contract-owner))
      err-owner-only
      (begin
        (map-set pools pool-id {
          pool-name: pool-name,
          total-supplied: u0,
          total-borrowed: u0,
          base-rate: base-rate,
          created-at: stacks-block-height,
          is-active: true
        })
        (ok pool-id)
      )
    )
  )
)

;; Supply liquidity to a pool
(define-public (supply-liquidity (pool-id uint) (amount uint))
  (match (map-get? pools pool-id)
    pool (if (and (get is-active pool) (> amount u0))
      (let (
        (current-position (default-to { supplied: u0, supplied-at: stacks-block-height, interest-earned: u0 }
          (map-get? user-positions { user: tx-sender, pool-id: pool-id })))
      )
        (begin
          (map-set user-positions
            { user: tx-sender, pool-id: pool-id }
            {
              supplied: (+ (get supplied current-position) amount),
              supplied-at: stacks-block-height,
              interest-earned: (get interest-earned current-position)
            }
          )
          (map-set pools pool-id
            (merge pool {
              total-supplied: (+ (get total-supplied pool) amount)
            })
          )
          (ok true)
        )
      )
      err-invalid-amount
    )
    err-pool-not-found
  )
)

;; Deposit collateral
(define-public (deposit-collateral (amount uint))
  (let ((loan-id (increment-loan-counter)))
    (if (<= amount u0)
      err-invalid-amount
      (begin
        (map-set collateral
          { user: tx-sender, loan-id: loan-id }
          {
            amount: amount,
            deposited-at: stacks-block-height
          }
        )
        (ok loan-id)
      )
    )
  )
)

;; Borrow from pool
(define-public (borrow (pool-id uint) (loan-id uint) (amount uint))
  (let (
    (pool (unwrap! (map-get? pools pool-id) err-pool-not-found))
    (collateral-info (unwrap! (map-get? collateral { user: tx-sender, loan-id: loan-id }) err-not-found))
    (collateral-amt (get amount collateral-info))
    (collateral-ratio (calculate-collateral-ratio collateral-amt amount))
  )
    (if (< collateral-ratio min-collateral-ratio)
      err-insufficient-collateral
      (if (> amount (get total-supplied pool))
        err-insufficient-balance
        (let ((interest-rate (calculate-interest-rate pool-id)))
          (begin
            (map-set loans loan-id {
              borrower: tx-sender,
              pool-id: pool-id,
              collateral-amount: collateral-amt,
              borrowed-amount: amount,
              interest-rate: interest-rate,
              borrowed-at: stacks-block-height,
              last-update: stacks-block-height,
              is-active: true
            })
            (map-set pools pool-id
              (merge pool {
                total-borrowed: (+ (get total-borrowed pool) amount)
              })
            )
            (ok true)
          )
        )
      )
    )
  )
)

;; Repay loan
(define-public (repay (loan-id uint) (amount uint))
  (match (map-get? loans loan-id)
    loan (if (and (is-eq (get borrower loan) tx-sender) (get is-active loan))
      (let (
        (repay-amount (if (>= amount (get borrowed-amount loan))
          (get borrowed-amount loan)
          amount))
        (new-borrowed (if (>= amount (get borrowed-amount loan))
          u0
          (- (get borrowed-amount loan) amount)))
      )
        (begin
          (map-set loans loan-id
            (merge loan {
              borrowed-amount: new-borrowed,
              is-active: (> new-borrowed u0),
              last-update: stacks-block-height
            })
          )
          (match (map-get? pools (get pool-id loan))
            pool (begin
              (map-set pools (get pool-id loan)
                (merge pool {
                  total-borrowed: (- (get total-borrowed pool) repay-amount)
                })
              )
              (ok true)
            )
            err-pool-not-found
          )
        )
      )
      err-unauthorized
    )
    err-not-found
  )
)

;; Withdraw collateral
(define-public (withdraw-collateral (loan-id uint))
  (match (map-get? loans loan-id)
    loan (if (and (is-eq (get borrower loan) tx-sender) (not (get is-active loan)))
      (match (map-get? collateral { user: tx-sender, loan-id: loan-id })
        collateral-info (begin
          (map-delete collateral { user: tx-sender, loan-id: loan-id })
          (ok (get amount collateral-info))
        )
        err-not-found
      )
      err-unauthorized
    )
    err-not-found
  )
)

;; Liquidate undercollateralized loan
(define-public (liquidate (loan-id uint))
  (match (map-get? loans loan-id)
    loan (if (get is-active loan)
      (let (
        (collateral-ratio (calculate-collateral-ratio
          (get collateral-amount loan)
          (get borrowed-amount loan)))
      )
        (if (< collateral-ratio liquidation-threshold)
          (begin
            (map-set loans loan-id
              (merge loan { is-active: false })
            )
            (ok true)
          )
          err-liquidation-not-allowed
        )
      )
      err-not-found
    )
    err-not-found
  )
)

;; Withdraw supplied liquidity
(define-public (withdraw-liquidity (pool-id uint) (amount uint))
  (match (map-get? user-positions { user: tx-sender, pool-id: pool-id })
    position (if (>= (get supplied position) amount)
      (begin
        (map-set user-positions
          { user: tx-sender, pool-id: pool-id }
          (merge position {
            supplied: (- (get supplied position) amount)
          })
        )
        (match (map-get? pools pool-id)
          pool (begin
            (map-set pools pool-id
              (merge pool {
                total-supplied: (- (get total-supplied pool) amount)
              })
            )
            (ok true)
          )
          err-pool-not-found
        )
      )
      err-insufficient-balance
    )
    err-not-found
  )
)

;; Read-only Functions

(define-read-only (get-pool-info (pool-id uint))
  (ok (map-get? pools pool-id))
)

(define-read-only (get-loan-details (loan-id uint))
  (ok (map-get? loans loan-id))
)

(define-read-only (get-user-position (user principal) (pool-id uint))
  (ok (map-get? user-positions { user: user, pool-id: pool-id }))
)

(define-read-only (calculate-interest-rate-public (pool-id uint))
  (ok (calculate-interest-rate pool-id))
)

(define-read-only (get-utilization-rate (pool-id uint))
  (ok (calculate-utilization-rate pool-id))
)

(define-read-only (get-collateral-ratio (loan-id uint))
  (match (map-get? loans loan-id)
    loan (ok (some (calculate-collateral-ratio
      (get collateral-amount loan)
      (get borrowed-amount loan))))
    (ok none)
  )
)

(define-read-only (check-liquidation (loan-id uint))
  (match (map-get? loans loan-id)
    loan (ok (< (calculate-collateral-ratio
      (get collateral-amount loan)
      (get borrowed-amount loan)) liquidation-threshold))
    (ok false)
  )
)

(define-read-only (get-pool-counter)
  (ok (var-get pool-counter))
)

(define-read-only (get-loan-counter)
  (ok (var-get loan-counter))
)

;; title: lending-pool-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

