;; Reward Token Contract
;; Smart contract to mint and distribute reward tokens based on performance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-transfer-failed (err u104))
(define-constant err-mint-limit-reached (err u105))
(define-constant err-already-exists (err u106))
(define-constant err-not-found (err u107))
(define-constant err-paused (err u108))

;; Token constants
(define-constant token-name "RewardToken")
(define-constant token-symbol "RWT")
(define-constant token-decimals u6)
(define-constant max-supply u1000000000000) ;; 1 million tokens with 6 decimals

;; Data Variables
(define-data-var total-supply uint u0)
(define-data-var contract-paused bool false)
(define-data-var mint-counter uint u0)

;; Data Maps

;; Token balances
(define-map balances
  principal
  uint
)

;; Authorized minters (managers, HR, admins)
(define-map authorized-minters
  principal
  bool
)

;; Token allowances for delegated transfers
(define-map allowances
  { owner: principal, spender: principal }
  uint
)

;; Reward history and attribution
(define-map reward-history
  uint
  {
    mint-id: uint,
    recipient: principal,
    amount: uint,
    minter: principal,
    reason: (string-ascii 256),
    timestamp: uint,
    achievement-hash: (string-ascii 64)
  }
)

;; User reward statistics
(define-map user-stats
  principal
  {
    total-rewards-received: uint,
    total-rewards-sent: uint,
    reward-count: uint,
    last-reward-block: uint
  }
)

;; Redemption tracking
(define-map redemptions
  uint
  {
    redemption-id: uint,
    user: principal,
    amount: uint,
    redemption-type: (string-ascii 50),
    timestamp: uint,
    is-processed: bool
  }
)

(define-data-var redemption-counter uint u0)

;; Read-only functions

(define-read-only (get-name)
  (ok token-name)
)

(define-read-only (get-symbol)
  (ok token-symbol)
)

(define-read-only (get-decimals)
  (ok token-decimals)
)

(define-read-only (get-total-supply)
  (ok (var-get total-supply))
)

(define-read-only (get-balance (account principal))
  (ok (default-to u0 (map-get? balances account)))
)

(define-read-only (get-allowance (owner principal) (spender principal))
  (ok (default-to u0 (map-get? allowances { owner: owner, spender: spender })))
)

(define-read-only (is-authorized-minter (minter principal))
  (default-to false (map-get? authorized-minters minter))
)

(define-read-only (get-reward-history (mint-id uint))
  (map-get? reward-history mint-id)
)

(define-read-only (get-user-statistics (user principal))
  (map-get? user-stats user)
)

(define-read-only (is-paused)
  (var-get contract-paused)
)

(define-read-only (get-redemption (redemption-id uint))
  (map-get? redemptions redemption-id)
)

;; Public functions

;; Mint new reward tokens
(define-public (mint
    (recipient principal)
    (amount uint)
    (reason (string-ascii 256))
    (achievement-hash (string-ascii 64))
  )
  (let
    (
      (mint-id (+ (var-get mint-counter) u1))
      (new-supply (+ (var-get total-supply) amount))
      (current-balance (unwrap! (get-balance recipient) err-transfer-failed))
    )
    ;; Validations
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (is-authorized-minter tx-sender) err-not-authorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= new-supply max-supply) err-mint-limit-reached)
    
    ;; Update balances and supply
    (map-set balances recipient (+ current-balance amount))
    (var-set total-supply new-supply)
    
    ;; Record reward history
    (map-set reward-history mint-id
      {
        mint-id: mint-id,
        recipient: recipient,
        amount: amount,
        minter: tx-sender,
        reason: reason,
        timestamp: burn-block-height,
        achievement-hash: achievement-hash
      }
    )
    
    ;; Update user statistics
    (update-user-stats recipient amount)
    
    ;; Increment counter
    (var-set mint-counter mint-id)
    
    (ok mint-id)
  )
)

;; Transfer tokens
(define-public (transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
  (let
    (
      (sender-balance (unwrap! (get-balance sender) err-insufficient-balance))
      (recipient-balance (unwrap! (get-balance recipient) err-transfer-failed))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (is-eq tx-sender sender) err-not-authorized)
    (asserts! (>= sender-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Update balances
    (map-set balances sender (- sender-balance amount))
    (map-set balances recipient (+ recipient-balance amount))
    
    ;; Update sender stats
    (update-sender-stats sender amount)
    
    (ok true)
  )
)

;; Approve allowance for delegated transfer
(define-public (approve (spender principal) (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) err-paused)
    (map-set allowances { owner: tx-sender, spender: spender } amount)
    (ok true)
  )
)

;; Transfer from approved allowance
(define-public (transfer-from (amount uint) (owner principal) (recipient principal))
  (let
    (
      (allowance (unwrap! (get-allowance owner tx-sender) err-not-authorized))
      (owner-balance (unwrap! (get-balance owner) err-insufficient-balance))
      (recipient-balance (unwrap! (get-balance recipient) err-transfer-failed))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (>= allowance amount) err-not-authorized)
    (asserts! (>= owner-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Update balances
    (map-set balances owner (- owner-balance amount))
    (map-set balances recipient (+ recipient-balance amount))
    
    ;; Update allowance
    (map-set allowances { owner: owner, spender: tx-sender } (- allowance amount))
    
    (ok true)
  )
)

;; Request token redemption
(define-public (redeem (amount uint) (redemption-type (string-ascii 50)))
  (let
    (
      (redemption-id (+ (var-get redemption-counter) u1))
      (user-balance (unwrap! (get-balance tx-sender) err-insufficient-balance))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (>= user-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Record redemption request
    (map-set redemptions redemption-id
      {
        redemption-id: redemption-id,
        user: tx-sender,
        amount: amount,
        redemption-type: redemption-type,
        timestamp: burn-block-height,
        is-processed: false
      }
    )
    
    (var-set redemption-counter redemption-id)
    (ok redemption-id)
  )
)

;; Process redemption (admin only)
(define-public (process-redemption (redemption-id uint))
  (let
    (
      (redemption-data (unwrap! (get-redemption redemption-id) err-not-found))
      (user (get user redemption-data))
      (amount (get amount redemption-data))
      (user-balance (unwrap! (get-balance user) err-insufficient-balance))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get is-processed redemption-data)) err-already-exists)
    (asserts! (>= user-balance amount) err-insufficient-balance)
    
    ;; Burn tokens
    (map-set balances user (- user-balance amount))
    (var-set total-supply (- (var-get total-supply) amount))
    
    ;; Mark as processed
    (map-set redemptions redemption-id
      (merge redemption-data { is-processed: true })
    )
    
    (ok true)
  )
)

;; Authorize minter
(define-public (authorize-minter (minter principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-minters minter true)
    (ok true)
  )
)

;; Revoke minter authorization
(define-public (revoke-minter (minter principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-minters minter)
    (ok true)
  )
)

;; Pause/unpause contract
(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused paused)
    (ok true)
  )
)

;; Private functions

;; Update user statistics after receiving reward
(define-private (update-user-stats (user principal) (amount uint))
  (let
    (
      (current-stats (default-to
        { total-rewards-received: u0, total-rewards-sent: u0, reward-count: u0, last-reward-block: u0 }
        (get-user-statistics user)
      ))
    )
    (map-set user-stats user
      {
        total-rewards-received: (+ (get total-rewards-received current-stats) amount),
        total-rewards-sent: (get total-rewards-sent current-stats),
        reward-count: (+ (get reward-count current-stats) u1),
        last-reward-block: burn-block-height
      }
    )
  )
)

;; Update sender statistics after transfer
(define-private (update-sender-stats (sender principal) (amount uint))
  (let
    (
      (current-stats (default-to
        { total-rewards-received: u0, total-rewards-sent: u0, reward-count: u0, last-reward-block: u0 }
        (get-user-statistics sender)
      ))
    )
    (map-set user-stats sender
      {
        total-rewards-received: (get total-rewards-received current-stats),
        total-rewards-sent: (+ (get total-rewards-sent current-stats) amount),
        reward-count: (get reward-count current-stats),
        last-reward-block: (get last-reward-block current-stats)
      }
    )
  )
)

;; Get circulating supply (total - burned)
(define-read-only (get-circulating-supply)
  (ok (var-get total-supply))
)

;; title: reward-token-contract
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

