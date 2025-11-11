;; Performance Verification Contract
;; Smart contract to validate achievements before token rewards are granted

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-already-verified (err u204))
(define-constant err-already-voted (err u205))
(define-constant err-not-pending (err u206))
(define-constant err-threshold-not-met (err u207))

;; Achievement status constants
(define-constant status-pending u1)
(define-constant status-approved u2)
(define-constant status-rejected u3)
(define-constant status-expired u4)

;; Achievement type constants
(define-constant achievement-sales u1)
(define-constant achievement-project u2)
(define-constant achievement-training u3)
(define-constant achievement-innovation u4)
(define-constant achievement-customer-satisfaction u5)

;; Data Variables
(define-data-var verification-counter uint u0)
(define-data-var default-threshold uint u2) ;; Default: 2 approvals needed
(define-data-var verification-timeout uint u1440) ;; ~10 days in blocks

;; Data Maps

;; Achievement submissions
(define-map achievements
  uint
  {
    achievement-id: uint,
    employee: principal,
    submitter: principal,
    achievement-type: uint,
    reward-amount: uint,
    evidence-hash: (string-ascii 128),
    description: (string-ascii 256),
    submission-block: uint,
    status: uint,
    approval-count: uint,
    rejection-count: uint
  }
)

;; Verifier votes on achievements
(define-map verifier-votes
  { achievement-id: uint, verifier: principal }
  {
    approved: bool,
    vote-block: uint,
    comment: (string-ascii 256)
  }
)

;; Authorized verifiers
(define-map authorized-verifiers
  principal
  {
    is-authorized: bool,
    verification-count: uint,
    approval-count: uint,
    rejection-count: uint
  }
)

;; Custom thresholds for achievement types
(define-map achievement-thresholds
  uint
  uint
)

;; Employee achievement history
(define-map employee-achievements
  principal
  (list 200 uint)
)

;; Verification metrics
(define-map verification-metrics
  uint
  {
    total-submissions: uint,
    approved: uint,
    rejected: uint,
    expired: uint,
    average-verification-time: uint
  }
)

;; Read-only functions

(define-read-only (get-achievement (achievement-id uint))
  (map-get? achievements achievement-id)
)

(define-read-only (get-verifier-vote (achievement-id uint) (verifier principal))
  (map-get? verifier-votes { achievement-id: achievement-id, verifier: verifier })
)

(define-read-only (is-authorized-verifier (verifier principal))
  (match (map-get? authorized-verifiers verifier)
    data (get is-authorized data)
    false
  )
)

(define-read-only (get-verifier-stats (verifier principal))
  (map-get? authorized-verifiers verifier)
)

(define-read-only (get-employee-achievements (employee principal))
  (default-to (list) (map-get? employee-achievements employee))
)

(define-read-only (get-threshold (achievement-type uint))
  (default-to (var-get default-threshold) (map-get? achievement-thresholds achievement-type))
)

(define-read-only (has-voted (achievement-id uint) (verifier principal))
  (is-some (get-verifier-vote achievement-id verifier))
)

(define-read-only (is-expired (achievement-id uint))
  (match (get-achievement achievement-id)
    achievement
      (let
        (
          (submission-block (get submission-block achievement))
          (timeout (var-get verification-timeout))
        )
        (>= burn-block-height (+ submission-block timeout))
      )
    true
  )
)

;; Public functions

;; Submit achievement for verification
(define-public (submit-achievement
    (employee principal)
    (achievement-type uint)
    (reward-amount uint)
    (evidence-hash (string-ascii 128))
    (description (string-ascii 256))
  )
  (let
    (
      (achievement-id (+ (var-get verification-counter) u1))
    )
    ;; Validations
    (asserts! (> reward-amount u0) err-invalid-input)
    (asserts! (> (len evidence-hash) u0) err-invalid-input)
    (asserts! (<= achievement-type achievement-customer-satisfaction) err-invalid-input)
    
    ;; Store achievement
    (map-set achievements achievement-id
      {
        achievement-id: achievement-id,
        employee: employee,
        submitter: tx-sender,
        achievement-type: achievement-type,
        reward-amount: reward-amount,
        evidence-hash: evidence-hash,
        description: description,
        submission-block: burn-block-height,
        status: status-pending,
        approval-count: u0,
        rejection-count: u0
      }
    )
    
    ;; Update employee achievement list
    (map-set employee-achievements employee
      (unwrap! (as-max-len? (append (get-employee-achievements employee) achievement-id) u200) err-invalid-input)
    )
    
    ;; Increment counter
    (var-set verification-counter achievement-id)
    
    (ok achievement-id)
  )
)

;; Verify achievement (approve or reject)
(define-public (verify-achievement
    (achievement-id uint)
    (approved bool)
    (comment (string-ascii 256))
  )
  (let
    (
      (achievement-data (unwrap! (get-achievement achievement-id) err-not-found))
      (threshold (get-threshold (get achievement-type achievement-data)))
    )
    ;; Validations
    (asserts! (is-authorized-verifier tx-sender) err-unauthorized)
    (asserts! (not (has-voted achievement-id tx-sender)) err-already-voted)
    (asserts! (is-eq (get status achievement-data) status-pending) err-not-pending)
    (asserts! (not (is-expired achievement-id)) err-not-pending)
    
    ;; Record vote
    (map-set verifier-votes
      { achievement-id: achievement-id, verifier: tx-sender }
      {
        approved: approved,
        vote-block: burn-block-height,
        comment: comment
      }
    )
    
    ;; Update achievement counts
    (let
      (
        (new-approval-count (if approved (+ (get approval-count achievement-data) u1) (get approval-count achievement-data)))
        (new-rejection-count (if approved (get rejection-count achievement-data) (+ (get rejection-count achievement-data) u1)))
        (new-status
          (if (>= new-approval-count threshold)
            status-approved
            (if (>= new-rejection-count threshold)
              status-rejected
              status-pending
            )
          )
        )
      )
      (map-set achievements achievement-id
        (merge achievement-data
          {
            approval-count: new-approval-count,
            rejection-count: new-rejection-count,
            status: new-status
          }
        )
      )
      
      ;; Update verifier stats
      (update-verifier-stats tx-sender approved)
      
      (ok new-status)
    )
  )
)

;; Mark expired achievements
(define-public (mark-expired (achievement-id uint))
  (let
    (
      (achievement-data (unwrap! (get-achievement achievement-id) err-not-found))
    )
    (asserts! (is-eq (get status achievement-data) status-pending) err-not-pending)
    (asserts! (is-expired achievement-id) err-invalid-input)
    
    (map-set achievements achievement-id
      (merge achievement-data { status: status-expired })
    )
    
    (ok true)
  )
)

;; Authorize verifier
(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-verifiers verifier
      {
        is-authorized: true,
        verification-count: u0,
        approval-count: u0,
        rejection-count: u0
      }
    )
    
    (ok true)
  )
)

;; Revoke verifier authorization
(define-public (revoke-verifier (verifier principal))
  (let
    (
      (verifier-data (unwrap! (get-verifier-stats verifier) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set authorized-verifiers verifier
      (merge verifier-data { is-authorized: false })
    )
    
    (ok true)
  )
)

;; Set threshold for achievement type
(define-public (set-achievement-threshold (achievement-type uint) (threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> threshold u0) err-invalid-input)
    (asserts! (<= achievement-type achievement-customer-satisfaction) err-invalid-input)
    
    (map-set achievement-thresholds achievement-type threshold)
    (ok true)
  )
)

;; Set default threshold
(define-public (set-default-threshold (threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> threshold u0) err-invalid-input)
    
    (var-set default-threshold threshold)
    (ok true)
  )
)

;; Set verification timeout
(define-public (set-verification-timeout (timeout uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> timeout u0) err-invalid-input)
    
    (var-set verification-timeout timeout)
    (ok true)
  )
)

;; Private functions

;; Update verifier statistics
(define-private (update-verifier-stats (verifier principal) (approved bool))
  (let
    (
      (current-stats (unwrap-panic (get-verifier-stats verifier)))
    )
    (map-set authorized-verifiers verifier
      {
        is-authorized: (get is-authorized current-stats),
        verification-count: (+ (get verification-count current-stats) u1),
        approval-count: (if approved (+ (get approval-count current-stats) u1) (get approval-count current-stats)),
        rejection-count: (if approved (get rejection-count current-stats) (+ (get rejection-count current-stats) u1))
      }
    )
    true
  )
)

;; Check if achievement is approved
(define-read-only (is-approved (achievement-id uint))
  (match (get-achievement achievement-id)
    achievement (is-eq (get status achievement) status-approved)
    false
  )
)

;; Get approval percentage for employee
(define-read-only (get-employee-approval-rate (employee principal))
  (let
    (
      (achievement-ids (get-employee-achievements employee))
      (total (len achievement-ids))
    )
    (if (is-eq total u0)
      u0
      (let
        (
          (approved-count (fold count-approved achievement-ids u0))
        )
        (/ (* approved-count u100) total)
      )
    )
  )
)

;; Helper to count approved achievements
(define-private (count-approved (achievement-id uint) (count uint))
  (if (is-approved achievement-id)
    (+ count u1)
    count
  )
)

;; title: performance-verification-contract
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

