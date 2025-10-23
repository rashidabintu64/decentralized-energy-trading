;; Energy Marketplace Contract
;; Facilitates peer-to-peer energy trading between producers and consumers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-listing-inactive (err u106))
(define-constant err-invalid-price (err u107))
(define-constant err-self-purchase (err u108))
(define-constant err-order-completed (err u109))
(define-constant err-delivery-not-confirmed (err u110))

;; Data Variables
(define-data-var listing-nonce uint u0)
(define-data-var order-nonce uint u0)
(define-data-var platform-fee-percentage uint u2) ;; 2% platform fee

;; Data Maps
(define-map producers
  principal
  {
    capacity: uint,
    price-per-kwh: uint,
    total-sales: uint,
    reputation-score: uint,
    is-active: bool
  }
)

(define-map consumers
  principal
  {
    total-purchases: uint,
    total-spent: uint,
    reputation-score: uint
  }
)

(define-map energy-listings
  uint
  {
    producer: principal,
    available-energy: uint,
    price-per-kwh: uint,
    min-purchase: uint,
    valid-until: uint,
    is-active: bool,
    created-at: uint
  }
)

(define-map orders
  uint
  {
    listing-id: uint,
    buyer: principal,
    seller: principal,
    energy-amount: uint,
    total-price: uint,
    status: (string-ascii 20),
    created-at: uint,
    completed-at: (optional uint),
    delivery-confirmed: bool
  }
)

(define-map escrow-balances
  uint
  uint
)

;; Read-only functions
(define-read-only (get-producer (producer-address principal))
  (map-get? producers producer-address)
)

(define-read-only (get-consumer (consumer-address principal))
  (map-get? consumers consumer-address)
)

(define-read-only (get-listing (listing-id uint))
  (map-get? energy-listings listing-id)
)

(define-read-only (get-order (order-id uint))
  (map-get? orders order-id)
)

(define-read-only (get-escrow-balance (order-id uint))
  (default-to u0 (map-get? escrow-balances order-id))
)

(define-read-only (get-platform-fee-percentage)
  (var-get platform-fee-percentage)
)

(define-read-only (calculate-total-cost (energy-amount uint) (price-per-kwh uint))
  (let
    (
      (base-cost (* energy-amount price-per-kwh))
      (platform-fee (/ (* base-cost (var-get platform-fee-percentage)) u100))
    )
    (ok {
      base-cost: base-cost,
      platform-fee: platform-fee,
      total-cost: (+ base-cost platform-fee)
    })
  )
)

;; Public functions

;; Register as energy producer
(define-public (register-producer (capacity uint) (price-per-kwh uint))
  (begin
    (asserts! (> capacity u0) err-invalid-amount)
    (asserts! (> price-per-kwh u0) err-invalid-price)
    (asserts! (is-none (map-get? producers tx-sender)) err-already-exists)
    (ok (map-set producers tx-sender {
      capacity: capacity,
      price-per-kwh: price-per-kwh,
      total-sales: u0,
      reputation-score: u100,
      is-active: true
    }))
  )
)

;; Update producer details
(define-public (update-producer (capacity uint) (price-per-kwh uint))
  (let
    (
      (producer-data (unwrap! (map-get? producers tx-sender) err-not-found))
    )
    (asserts! (> capacity u0) err-invalid-amount)
    (asserts! (> price-per-kwh u0) err-invalid-price)
    (ok (map-set producers tx-sender
      (merge producer-data {
        capacity: capacity,
        price-per-kwh: price-per-kwh
      })
    ))
  )
)

;; Create energy listing
(define-public (create-listing (available-energy uint) (price-per-kwh uint) (min-purchase uint) (valid-until uint))
  (let
    (
      (listing-id (+ (var-get listing-nonce) u1))
      (producer-data (unwrap! (map-get? producers tx-sender) err-not-found))
    )
    (asserts! (get is-active producer-data) err-unauthorized)
    (asserts! (> available-energy u0) err-invalid-amount)
    (asserts! (> price-per-kwh u0) err-invalid-price)
    (asserts! (>= available-energy min-purchase) err-invalid-amount)
    (asserts! (> valid-until block-height) err-invalid-amount)
    
    (map-set energy-listings listing-id {
      producer: tx-sender,
      available-energy: available-energy,
      price-per-kwh: price-per-kwh,
      min-purchase: min-purchase,
      valid-until: valid-until,
      is-active: true,
      created-at: block-height
    })
    (var-set listing-nonce listing-id)
    (ok listing-id)
  )
)

;; Purchase energy
(define-public (purchase-energy (listing-id uint) (energy-amount uint))
  (let
    (
      (listing (unwrap! (map-get? energy-listings listing-id) err-not-found))
      (order-id (+ (var-get order-nonce) u1))
      (cost-data (unwrap! (calculate-total-cost energy-amount (get price-per-kwh listing)) err-invalid-amount))
      (total-cost (get total-cost cost-data))
    )
    (asserts! (get is-active listing) err-listing-inactive)
    (asserts! (<= block-height (get valid-until listing)) err-listing-inactive)
    (asserts! (not (is-eq tx-sender (get producer listing))) err-self-purchase)
    (asserts! (>= energy-amount (get min-purchase listing)) err-invalid-amount)
    (asserts! (<= energy-amount (get available-energy listing)) err-invalid-amount)
    
    ;; Transfer payment to escrow
    (try! (stx-transfer? total-cost tx-sender (as-contract tx-sender)))
    
    ;; Create order
    (map-set orders order-id {
      listing-id: listing-id,
      buyer: tx-sender,
      seller: (get producer listing),
      energy-amount: energy-amount,
      total-price: total-cost,
      status: "pending",
      created-at: block-height,
      completed-at: none,
      delivery-confirmed: false
    })
    
    ;; Update escrow balance
    (map-set escrow-balances order-id total-cost)
    
    ;; Update listing
    (map-set energy-listings listing-id
      (merge listing {
        available-energy: (- (get available-energy listing) energy-amount)
      })
    )
    
    ;; Initialize consumer record if needed
    (if (is-none (map-get? consumers tx-sender))
      (map-set consumers tx-sender {
        total-purchases: u0,
        total-spent: u0,
        reputation-score: u100
      })
      true
    )
    
    (var-set order-nonce order-id)
    (ok order-id)
  )
)

;; Confirm energy delivery (called by buyer)
(define-public (confirm-delivery (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders order-id) err-not-found))
      (escrow-amount (unwrap! (map-get? escrow-balances order-id) err-not-found))
      (seller (get seller order))
      (buyer (get buyer order))
    )
    (asserts! (is-eq tx-sender buyer) err-unauthorized)
    (asserts! (is-eq (get status order) "pending") err-order-completed)
    
    ;; Calculate platform fee and seller payment
    (let
      (
        (platform-fee (/ (* escrow-amount (var-get platform-fee-percentage)) u100))
        (seller-payment (- escrow-amount platform-fee))
      )
      ;; Transfer payment to seller
      (try! (as-contract (stx-transfer? seller-payment tx-sender seller)))
      
      ;; Transfer platform fee to contract owner
      (try! (as-contract (stx-transfer? platform-fee tx-sender contract-owner)))
      
      ;; Update order status
      (map-set orders order-id
        (merge order {
          status: "completed",
          completed-at: (some block-height),
          delivery-confirmed: true
        })
      )
      
      ;; Clear escrow
      (map-delete escrow-balances order-id)
      
      ;; Update producer stats
      (match (map-get? producers seller)
        producer-data
        (map-set producers seller
          (merge producer-data {
            total-sales: (+ (get total-sales producer-data) (get energy-amount order))
          })
        )
        false
      )
      
      ;; Update consumer stats
      (match (map-get? consumers buyer)
        consumer-data
        (map-set consumers buyer
          (merge consumer-data {
            total-purchases: (+ (get total-purchases consumer-data) (get energy-amount order)),
            total-spent: (+ (get total-spent consumer-data) escrow-amount)
          })
        )
        false
      )
      
      (ok true)
    )
  )
)

;; Deactivate listing
(define-public (deactivate-listing (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? energy-listings listing-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get producer listing)) err-unauthorized)
    (ok (map-set energy-listings listing-id
      (merge listing { is-active: false })
    ))
  )
)

;; Admin function to update platform fee
(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u10) err-invalid-amount) ;; Max 10% fee
    (ok (var-set platform-fee-percentage new-fee))
  )
)

