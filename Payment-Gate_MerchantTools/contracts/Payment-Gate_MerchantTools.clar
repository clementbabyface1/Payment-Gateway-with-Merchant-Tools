;; Payment Gateway with Merchant Tools
;; A comprehensive payment processing system with merchant management

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-insufficient-balance (err u105))
(define-constant err-payment-expired (err u106))
(define-constant err-payment-completed (err u107))
(define-constant err-payment-cancelled (err u108))
(define-constant err-merchant-suspended (err u109))
(define-constant err-invalid-fee (err u110))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (basis points)
(define-data-var next-merchant-id uint u1)
(define-data-var next-payment-id uint u1)
(define-data-var treasury principal contract-owner)

;; Merchant Data
(define-map merchants
  { merchant-id: uint }
  {
    owner: principal,
    name: (string-ascii 50),
    active: bool,
    total-volume: uint,
    total-transactions: uint,
    custom-fee: (optional uint),
    created-at: uint
  }
)

(define-map merchant-by-owner
  { owner: principal }
  { merchant-id: uint }
)

;; Payment Data
(define-map payments
  { payment-id: uint }
  {
    merchant-id: uint,
    payer: (optional principal),
    amount: uint,
    fee: uint,
    status: (string-ascii 20),
    reference: (string-ascii 100),
    memo: (string-ascii 200),
    created-tx: uint,
    completed-tx: (optional uint),
    expiry-tx: uint
  }
)

;; Merchant Balances
(define-map merchant-balances
  { merchant-id: uint }
  { balance: uint }
)

;; Settlement History
(define-map settlements
  { merchant-id: uint, settlement-id: uint }
  {
    amount: uint,
    recipient: principal,
    settled-at: uint
  }
)

(define-map merchant-settlement-count
  { merchant-id: uint }
  { count: uint }
)

;; Read-only functions

(define-read-only (get-platform-fee)
  (var-get platform-fee-percentage)
)

(define-read-only (get-treasury)
  (var-get treasury)
)

(define-read-only (get-merchant (merchant-id uint))
  (map-get? merchants { merchant-id: merchant-id })
)

(define-read-only (get-merchant-by-owner (owner principal))
  (match (map-get? merchant-by-owner { owner: owner })
    entry (get-merchant (get merchant-id entry))
    none
  )
)

(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

(define-read-only (get-merchant-balance (merchant-id uint))
  (default-to 
    { balance: u0 }
    (map-get? merchant-balances { merchant-id: merchant-id })
  )
)

(define-read-only (calculate-fee (amount uint) (merchant-id uint))
  (let
    (
      (merchant-data (unwrap! (get-merchant merchant-id) (err err-not-found)))
      (fee-rate (default-to (var-get platform-fee-percentage) (get custom-fee merchant-data)))
    )
    (ok (/ (* amount fee-rate) u10000))
  )
)

(define-read-only (get-settlement (merchant-id uint) (settlement-id uint))
  (map-get? settlements { merchant-id: merchant-id, settlement-id: settlement-id })
)

;; Private functions

(define-private (get-tx-counter)
  ;; Since block-height is not available, we use a combination of contract state
  ;; This provides a monotonically increasing counter
  (+ (var-get next-payment-id) (var-get next-merchant-id))
)

;; Public functions - Merchant Management

(define-public (register-merchant (name (string-ascii 50)))
  (let
    (
      (merchant-id (var-get next-merchant-id))
      (current-tx (get-tx-counter))
    )
    (asserts! (is-none (map-get? merchant-by-owner { owner: tx-sender })) err-already-exists)
    
    (map-set merchants
      { merchant-id: merchant-id }
      {
        owner: tx-sender,
        name: name,
        active: true,
        total-volume: u0,
        total-transactions: u0,
        custom-fee: none,
        created-at: current-tx
      }
    )
    
    (map-set merchant-by-owner
      { owner: tx-sender }
      { merchant-id: merchant-id }
    )
    
    (map-set merchant-balances
      { merchant-id: merchant-id }
      { balance: u0 }
    )
    
    (var-set next-merchant-id (+ merchant-id u1))
    (ok merchant-id)
  )
)

(define-public (update-merchant-status (merchant-id uint) (active bool))
  (let
    (
      (merchant (unwrap! (get-merchant merchant-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set merchants
      { merchant-id: merchant-id }
      (merge merchant { active: active })
    )
    (ok true)
  )
)

(define-public (set-custom-fee (merchant-id uint) (fee-percentage (optional uint)))
  (let
    (
      (merchant (unwrap! (get-merchant merchant-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! 
      (or 
        (is-none fee-percentage)
        (<= (unwrap-panic fee-percentage) u1000)
      )
      err-invalid-fee
    )
    
    (map-set merchants
      { merchant-id: merchant-id }
      (merge merchant { custom-fee: fee-percentage })
    )
    (ok true)
  )
)

;; Public functions - Payment Processing

(define-public (create-payment 
    (merchant-id uint) 
    (amount uint) 
    (reference (string-ascii 100))
    (memo (string-ascii 200))
    (expiry-offset uint))
  (let
    (
      (merchant (unwrap! (get-merchant merchant-id) err-not-found))
      (payment-id (var-get next-payment-id))
      (current-tx (get-tx-counter))
      (fee (unwrap! (calculate-fee amount merchant-id) err-invalid-amount))
    )
    (asserts! (get active merchant) err-merchant-suspended)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> expiry-offset u0) err-invalid-amount)
    
    (map-set payments
      { payment-id: payment-id }
      {
        merchant-id: merchant-id,
        payer: none,
        amount: amount,
        fee: fee,
        status: "pending",
        reference: reference,
        memo: memo,
        created-tx: current-tx,
        completed-tx: none,
        expiry-tx: (+ current-tx expiry-offset)
      }
    )
    
    (var-set next-payment-id (+ payment-id u1))
    (ok payment-id)
  )
)

(define-public (process-payment (payment-id uint))
  (let
    (
      (payment (unwrap! (get-payment payment-id) err-not-found))
      (merchant (unwrap! (get-merchant (get merchant-id payment)) err-not-found))
      (current-tx (get-tx-counter))
      (merchant-balance (get balance (get-merchant-balance (get merchant-id payment))))
      (total-amount (get amount payment))
      (fee (get fee payment))
      (merchant-net (- total-amount fee))
    )
    (asserts! (is-eq (get status payment) "pending") err-payment-completed)
    (asserts! (<= current-tx (get expiry-tx payment)) err-payment-expired)
    
    ;; Transfer payment amount from payer
    (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
    
    ;; Update payment status
    (map-set payments
      { payment-id: payment-id }
      (merge payment {
        payer: (some tx-sender),
        status: "completed",
        completed-tx: (some current-tx)
      })
    )
    
    ;; Update merchant balance
    (map-set merchant-balances
      { merchant-id: (get merchant-id payment) }
      { balance: (+ merchant-balance merchant-net) }
    )
    
    ;; Update merchant stats
    (map-set merchants
      { merchant-id: (get merchant-id payment) }
      (merge merchant {
        total-volume: (+ (get total-volume merchant) total-amount),
        total-transactions: (+ (get total-transactions merchant) u1)
      })
    )
    
    ;; Transfer fee to treasury
    (try! (as-contract (stx-transfer? fee tx-sender (var-get treasury))))
    
    (ok true)
  )
)

(define-public (cancel-payment (payment-id uint))
  (let
    (
      (payment (unwrap! (get-payment payment-id) err-not-found))
      (merchant (unwrap! (get-merchant (get merchant-id payment)) err-not-found))
    )
    (asserts! (is-eq (get owner merchant) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status payment) "pending") err-payment-completed)
    
    (map-set payments
      { payment-id: payment-id }
      (merge payment { status: "cancelled" })
    )
    (ok true)
  )
)

;; Public functions - Settlement

(define-public (withdraw-balance (merchant-id uint) (amount uint))
  (let
    (
      (merchant (unwrap! (get-merchant merchant-id) err-not-found))
      (current-balance (get balance (get-merchant-balance merchant-id)))
      (settlement-count (default-to { count: u0 } 
        (map-get? merchant-settlement-count { merchant-id: merchant-id })))
      (current-tx (get-tx-counter))
    )
    (asserts! (is-eq (get owner merchant) tx-sender) err-unauthorized)
    (asserts! (>= current-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Update merchant balance
    (map-set merchant-balances
      { merchant-id: merchant-id }
      { balance: (- current-balance amount) }
    )
    
    ;; Record settlement
    (map-set settlements
      { merchant-id: merchant-id, settlement-id: (get count settlement-count) }
      {
        amount: amount,
        recipient: tx-sender,
        settled-at: current-tx
      }
    )
    
    (map-set merchant-settlement-count
      { merchant-id: merchant-id }
      { count: (+ (get count settlement-count) u1) }
    )
    
    ;; Transfer funds
    (try! (as-contract (stx-transfer? amount tx-sender (get owner merchant))))
    
    (ok true)
  )
)

;; Admin functions

(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u1000) err-invalid-fee) ;; Max 10%
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)

(define-public (set-treasury (new-treasury principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set treasury new-treasury)
    (ok true)
  )
)

(define-public (withdraw-treasury (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (ok true)
  )
)