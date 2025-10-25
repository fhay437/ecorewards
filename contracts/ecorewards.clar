;; EcoRewards - Sustainable Action Incentive Platform

(define-trait eco-action-trait
  ((transfer (uint principal principal) (response bool uint))
   (get-owner (uint) (response (optional principal) uint))
   (get-last-token-id () (response uint uint))
   (get-token-uri (uint) (response (optional (string-utf8 256)) uint))))

(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-BELOW-THRESHOLD (err u201))
(define-constant ERR-INVALID-ACTION (err u202))
(define-constant ERR-REWARD-CLAIMED (err u203))
(define-constant ERR-PAUSED (err u204))
(define-constant ERR-TRANSFER-FAILED (err u205))
(define-constant ERR-INSUFFICIENT-CREDITS (err u206))
(define-constant ERR-NOT-FOUND (err u207))
(define-constant ERR-ZERO-AMOUNT (err u208))
(define-constant ERR-BATCH-TOO-LARGE (err u209))

(define-constant contract-owner tx-sender)
(define-constant eco-token-uri "https://ecorewards.green/carbon-credit")
(define-constant bonus-multiplier u5)
(define-constant reward-rate u15)
(define-constant weekly-blocks u1008)
(define-constant max-batch-size u10)

(define-data-var min-action-value uint u500000)
(define-data-var total-carbon-offset uint u0)
(define-data-var active-users uint u0)
(define-data-var system-paused bool false)
(define-data-var action-counter uint u0)

(define-map user-stats principal 
  {total-offset: uint, action-count: uint, last-block: uint, 
   bonus-taken: bool, streak: uint})

(define-map action-log uint 
  {user: principal, amount: uint, block: uint, 
   token-id: uint, category: (optional (string-ascii 64))})

(define-fungible-token carbon-credit)

(define-private (is-owner) (is-eq tx-sender contract-owner))

(define-private (get-user-data (user principal))
  (default-to {total-offset: u0, action-count: u0, last-block: u0, 
               bonus-taken: false, streak: u0}
              (map-get? user-stats user)))

(define-private (update-user-stats (user principal) (amount uint))
  (let ((data (get-user-data user))
        (new-count (+ (get action-count data) u1))
        (new-total (+ (get total-offset data) amount))
        (prev-block (get last-block data))
        (new-streak (if (< (- block-height prev-block) weekly-blocks)
                       (+ (get streak data) u1) u1)))
    (map-set user-stats user
      {total-offset: new-total, action-count: new-count, 
       last-block: block-height, bonus-taken: (get bonus-taken data), 
       streak: new-streak})))

(define-public (record-action (amount uint) (category (optional (string-ascii 64))))
  (begin
    (asserts! (not (var-get system-paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= amount (var-get min-action-value)) ERR-BELOW-THRESHOLD)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set total-carbon-offset (+ (var-get total-carbon-offset) amount))
    (update-user-stats tx-sender amount)
    (try! (ft-mint? carbon-credit amount tx-sender))
    (map-set action-log (var-get action-counter)
      {user: tx-sender, amount: amount, block: block-height, 
       token-id: (var-get action-counter), category: category})
    (var-set action-counter (+ (var-get action-counter) u1))
    (if (is-eq (get action-count (get-user-data tx-sender)) u1)
        (var-set active-users (+ (var-get active-users) u1)) true)
    (ok true)))

(define-public (claim-bonus)
  (let ((data (get-user-data tx-sender)))
    (begin
      (asserts! (not (var-get system-paused)) ERR-PAUSED)
      (asserts! (>= (get total-offset data) 
        (* (var-get min-action-value) bonus-multiplier)) ERR-INSUFFICIENT-CREDITS)
      (asserts! (not (get bonus-taken data)) ERR-REWARD-CLAIMED)
      (map-set user-stats tx-sender (merge data {bonus-taken: true}))
      (try! (ft-mint? carbon-credit 
        (/ (get total-offset data) reward-rate) tx-sender))
      (ok true))))

(define-public (set-threshold (new-min uint))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> new-min u0) ERR-ZERO-AMOUNT)
    (var-set min-action-value new-min)
    (ok true)))

(define-public (toggle-pause)
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (var-set system-paused (not (var-get system-paused)))
    (ok true)))

(define-public (withdraw (amount uint))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
    (ok true)))

;; NEW FUNCTION 1: Transfer carbon credits between users
(define-public (transfer-credits (amount uint) (recipient principal))
  (begin
    (asserts! (not (var-get system-paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= (ft-get-balance carbon-credit tx-sender) amount) 
              ERR-INSUFFICIENT-CREDITS)
    (try! (ft-transfer? carbon-credit amount tx-sender recipient))
    (ok true)))

(define-private (process-batch-action 
  (item {amount: uint, category: (optional (string-ascii 64))})
  (previous (response uint uint)))
  (let ((amount (get amount item))
        (category (get category item)))
    (begin
      (unwrap! previous previous)
      (asserts! (>= amount (var-get min-action-value)) ERR-BELOW-THRESHOLD)
      (unwrap! (stx-transfer? amount tx-sender (as-contract tx-sender)) 
               ERR-TRANSFER-FAILED)
      (var-set total-carbon-offset (+ (var-get total-carbon-offset) amount))
      (update-user-stats tx-sender amount)
      (unwrap! (ft-mint? carbon-credit amount tx-sender) ERR-TRANSFER-FAILED)
      (map-set action-log (var-get action-counter)
        {user: tx-sender, amount: amount, block: block-height, 
         token-id: (var-get action-counter), category: category})
      (var-set action-counter (+ (var-get action-counter) u1))
      (if (is-eq (get action-count (get-user-data tx-sender)) u1)
          (var-set active-users (+ (var-get active-users) u1)) true)
      (ok (+ (unwrap! previous ERR-TRANSFER-FAILED) u1)))))

;; NEW FUNCTION 3: Get leaderboard stats for a user
(define-read-only (get-user-leaderboard-stats (user principal))
  (let ((user-data (get-user-data user)))
    (ok {
      user: user,
      total-offset: (get total-offset user-data),
      action-count: (get action-count user-data),
      streak: (get streak user-data),
      bonus-taken: (get bonus-taken user-data),
      last-block: (get last-block user-data)
    })))

;; NEW FUNCTION 4: Reset user bonus eligibility (admin only)
(define-public (reset-user-bonus (user principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? user-stats user)
      data (begin
        (map-set user-stats user (merge data {bonus-taken: false}))
        (ok true))
      ERR-NOT-FOUND)))

(define-read-only (get-user-profile (user principal))
  (match (map-get? user-stats user)
    data (ok data)
    ERR-NOT-FOUND))

(define-read-only (get-action-info (id uint))
  (match (map-get? action-log id)
    record (ok record)
    ERR-NOT-FOUND))

(define-read-only (get-platform-stats)
  (ok {total-offset: (var-get total-carbon-offset),
       users: (var-get active-users),
       min-value: (var-get min-action-value),
       paused: (var-get system-paused),
       counter: (var-get action-counter)}))

(define-read-only (get-credit-balance (user principal))
  (ok (ft-get-balance carbon-credit user)))