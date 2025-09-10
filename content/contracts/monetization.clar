;; Content Monetization Smart Contract
;; Enables creators to monetize content with flexible pricing and access control

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u102))
(define-constant ERR_ALREADY_EXISTS (err u103))
(define-constant ERR_INVALID_PRICE (err u104))
(define-constant ERR_TRANSFER_FAILED (err u105))
(define-constant ERR_INVALID_INPUT (err u106))
(define-constant PLATFORM_FEE_PERCENT u5) ;; 5% platform fee

;; Data Variables
(define-data-var next-content-id uint u1)
(define-data-var platform-treasury principal CONTRACT_OWNER)

;; Data Maps
(define-map content-registry
  { content-id: uint }
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    price: uint,
    content-hash: (string-ascii 64),
    created-at: uint,
    is-active: bool,
    total-purchases: uint,
    total-revenue: uint
  }
)

(define-map content-access
  { content-id: uint, user: principal }
  {
    purchased-at: uint,
    access-type: (string-ascii 20) ;; "purchase" or "subscription"
  }
)

(define-map creator-stats
  { creator: principal }
  {
    total-content: uint,
    total-revenue: uint,
    total-sales: uint
  }
)

(define-map subscriptions
  { creator: principal, subscriber: principal }
  {
    started-at: uint,
    expires-at: uint,
    monthly-fee: uint,
    is-active: bool
  }
)

;; Read-only functions
(define-read-only (get-content-info (content-id uint))
  (map-get? content-registry { content-id: content-id })
)

(define-read-only (has-access (content-id uint) (user principal))
  (is-some (map-get? content-access { content-id: content-id, user: user }))
)

(define-read-only (get-creator-stats (creator principal))
  (default-to 
    { total-content: u0, total-revenue: u0, total-sales: u0 }
    (map-get? creator-stats { creator: creator })
  )
)

(define-read-only (get-subscription (creator principal) (subscriber principal))
  (map-get? subscriptions { creator: creator, subscriber: subscriber })
)

(define-read-only (is-subscription-active (creator principal) (subscriber principal))
  (match (map-get? subscriptions { creator: creator, subscriber: subscriber })
    sub (and (get is-active sub) (> (get expires-at sub) block-height))
    false
  )
)

(define-read-only (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM_FEE_PERCENT) u100)
)

;; Private functions
;; Added input validation helper functions
(define-private (is-valid-string (str (string-ascii 500)))
  (and (> (len str) u0) (<= (len str) u500))
)

(define-private (is-valid-hash (hash (string-ascii 64)))
  (and (> (len hash) u0) (<= (len hash) u64))
)

(define-private (is-valid-title (title (string-ascii 100)))
  (and (> (len title) u0) (<= (len title) u100))
)

(define-private (update-creator-stats (creator principal) (revenue uint))
  (let ((current-stats (get-creator-stats creator)))
    (map-set creator-stats
      { creator: creator }
      {
        total-content: (+ (get total-content current-stats) u1),
        total-revenue: (+ (get total-revenue current-stats) revenue),
        total-sales: (+ (get total-sales current-stats) u1)
      }
    )
  )
)

(define-private (process-payment (amount uint) (creator principal))
  (let (
    (platform-fee (calculate-platform-fee amount))
    (creator-amount (- amount platform-fee))
  )
    (and
      ;; Transfer platform fee
      (is-ok (stx-transfer? platform-fee tx-sender (var-get platform-treasury)))
      ;; Transfer creator amount
      (is-ok (stx-transfer? creator-amount tx-sender creator))
    )
  )
)

;; Public functions
(define-public (create-content 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (price uint)
  (content-hash (string-ascii 64))
)
  (let ((content-id (var-get next-content-id)))
    (asserts! (> price u0) ERR_INVALID_PRICE)
    ;; Added input validation for all string parameters
    (asserts! (is-valid-title title) ERR_INVALID_INPUT)
    (asserts! (is-valid-string description) ERR_INVALID_INPUT)
    (asserts! (is-valid-hash content-hash) ERR_INVALID_INPUT)
    
    (map-set content-registry
      { content-id: content-id }
      {
        creator: tx-sender,
        title: title,
        description: description,
        price: price,
        content-hash: content-hash,
        created-at: block-height,
        is-active: true,
        total-purchases: u0,
        total-revenue: u0
      }
    )
    
    (var-set next-content-id (+ content-id u1))
    (ok content-id)
  )
)

;; Added content-id validation
(define-public (purchase-content (content-id uint))
  (begin
    (asserts! (> content-id u0) ERR_INVALID_INPUT)
    (asserts! (< content-id (var-get next-content-id)) ERR_NOT_FOUND)
    
    (match (map-get? content-registry { content-id: content-id })
      content-info
      (let (
        (price (get price content-info))
        (creator (get creator content-info))
      )
        (asserts! (get is-active content-info) ERR_NOT_FOUND)
        (asserts! (not (has-access content-id tx-sender)) ERR_ALREADY_EXISTS)
        
        (asserts! (process-payment price creator) ERR_TRANSFER_FAILED)
        
        ;; Grant access
        (map-set content-access
          { content-id: content-id, user: tx-sender }
          { purchased-at: block-height, access-type: "purchase" }
        )
        
        ;; Update content stats
        (map-set content-registry
          { content-id: content-id }
          (merge content-info {
            total-purchases: (+ (get total-purchases content-info) u1),
            total-revenue: (+ (get total-revenue content-info) price)
          })
        )
        
        ;; Update creator stats
        (update-creator-stats creator price)
        (ok true)
      )
      ERR_NOT_FOUND
    )
  )
)

;; Added creator principal validation
(define-public (subscribe-to-creator (creator principal) (monthly-fee uint))
  (let ((expires-at (+ block-height u4320))) ;; ~30 days in blocks
    (asserts! (> monthly-fee u0) ERR_INVALID_PRICE)
    (asserts! (not (is-eq creator tx-sender)) ERR_INVALID_INPUT)
    (asserts! (not (is-subscription-active creator tx-sender)) ERR_ALREADY_EXISTS)
    
    (asserts! (process-payment monthly-fee creator) ERR_TRANSFER_FAILED)
    
    (map-set subscriptions
      { creator: creator, subscriber: tx-sender }
      {
        started-at: block-height,
        expires-at: expires-at,
        monthly-fee: monthly-fee,
        is-active: true
      }
    )
    (ok expires-at)
  )
)

;; Added creator validation in renew-subscription
(define-public (renew-subscription (creator principal))
  (begin
    (asserts! (not (is-eq creator tx-sender)) ERR_INVALID_INPUT)
    
    (match (map-get? subscriptions { creator: creator, subscriber: tx-sender })
      sub
      (let ((monthly-fee (get monthly-fee sub)))
        (asserts! (get is-active sub) ERR_NOT_FOUND)
        
        (asserts! (process-payment monthly-fee creator) ERR_TRANSFER_FAILED)
        
        (map-set subscriptions
          { creator: creator, subscriber: tx-sender }
          (merge sub { expires-at: (+ block-height u4320) })
        )
        (ok (+ block-height u4320))
      )
      ERR_NOT_FOUND
    )
  )
)

;; Added content-id validation in toggle-content-status
(define-public (toggle-content-status (content-id uint))
  (begin
    (asserts! (> content-id u0) ERR_INVALID_INPUT)
    (asserts! (< content-id (var-get next-content-id)) ERR_NOT_FOUND)
    
    (match (map-get? content-registry { content-id: content-id })
      content-info
      (begin
        (asserts! (is-eq tx-sender (get creator content-info)) ERR_UNAUTHORIZED)
        (map-set content-registry
          { content-id: content-id }
          (merge content-info { is-active: (not (get is-active content-info)) })
        )
        (ok (not (get is-active content-info)))
      )
      ERR_NOT_FOUND
    )
  )
)

;; Added content-id and price validation in update-content-price
(define-public (update-content-price (content-id uint) (new-price uint))
  (begin
    (asserts! (> content-id u0) ERR_INVALID_INPUT)
    (asserts! (< content-id (var-get next-content-id)) ERR_NOT_FOUND)
    (asserts! (> new-price u0) ERR_INVALID_PRICE)
    
    (match (map-get? content-registry { content-id: content-id })
      content-info
      (begin
        (asserts! (is-eq tx-sender (get creator content-info)) ERR_UNAUTHORIZED)
        (map-set content-registry
          { content-id: content-id }
          (merge content-info { price: new-price })
        )
        (ok new-price)
      )
      ERR_NOT_FOUND
    )
  )
)

;; Added creator validation in cancel-subscription
(define-public (cancel-subscription (creator principal))
  (begin
    (asserts! (not (is-eq creator tx-sender)) ERR_INVALID_INPUT)
    
    (match (map-get? subscriptions { creator: creator, subscriber: tx-sender })
      sub
      (begin
        (map-set subscriptions
          { creator: creator, subscriber: tx-sender }
          (merge sub { is-active: false })
        )
        (ok true)
      )
      ERR_NOT_FOUND
    )
  )
)

;; Admin functions
;; Added treasury validation in set-platform-treasury
(define-public (set-platform-treasury (new-treasury principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq new-treasury 'SP000000000000000000002Q6VF78)) ERR_INVALID_INPUT)
    (var-set platform-treasury new-treasury)
    (ok new-treasury)
  )
)

(define-public (get-content-for-subscriber (content-id uint) (subscriber principal))
  (match (map-get? content-registry { content-id: content-id })
    content-info
    (let ((creator (get creator content-info)))
      (if (or 
            (has-access content-id subscriber)
            (is-subscription-active creator subscriber)
          )
        (ok (get content-hash content-info))
        ERR_UNAUTHORIZED
      )
    )
    ERR_NOT_FOUND
  )
)
