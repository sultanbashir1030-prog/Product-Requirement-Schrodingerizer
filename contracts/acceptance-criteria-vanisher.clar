;; acceptance-criteria-vanisher
;; Removes exactly one crucial detail from every requirement

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-detail (err u103))
(define-constant err-no-details (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-already-vanished (err u106))
(define-constant err-cannot-restore (err u107))

;; Data Variables
(define-data-var requirement-counter uint u0)
(define-data-var total-vanished uint u0)

;; Data Maps
(define-map requirements
  uint
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-utf8 500),
    priority: uint,
    detail-count: uint,
    vanished-detail-index: (optional uint),
    created-at: uint,
    updated-at: uint,
    is-active: bool
  }
)

(define-map requirement-details
  { requirement-id: uint, detail-index: uint }
  {
    content: (string-utf8 300),
    is-vanished: bool,
    vanished-at: (optional uint),
    importance-level: uint
  }
)

(define-map vanish-history
  { requirement-id: uint, vanish-count: uint }
  {
    detail-index: uint,
    vanished-by: principal,
    vanished-at: uint,
    reason: (string-utf8 200)
  }
)

(define-map requirement-access
  { requirement-id: uint, user: principal }
  { can-modify: bool, access-level: uint }
)

;; Private Functions
(define-private (is-requirement-owner (requirement-id uint) (user principal))
  (match (map-get? requirements requirement-id)
    requirement (is-eq (get creator requirement) user)
    false
  )
)

(define-private (has-modify-access (requirement-id uint) (user principal))
  (or
    (is-requirement-owner requirement-id user)
    (match (map-get? requirement-access { requirement-id: requirement-id, user: user })
      access (get can-modify access)
      false
    )
  )
)

(define-private (calculate-vanish-index (requirement-id uint) (detail-count uint))
  (let
    (
      (block-height-seed (mod stacks-block-height detail-count))
      (requirement-seed (mod requirement-id detail-count))
      (combined-seed (+ block-height-seed requirement-seed))
    )
    (mod combined-seed detail-count)
  )
)

;; Read-only Functions
(define-read-only (get-requirement (requirement-id uint))
  (ok (map-get? requirements requirement-id))
)

(define-read-only (get-requirement-detail (requirement-id uint) (detail-index uint))
  (ok (map-get? requirement-details { requirement-id: requirement-id, detail-index: detail-index }))
)

(define-read-only (get-vanish-history (requirement-id uint) (vanish-count uint))
  (ok (map-get? vanish-history { requirement-id: requirement-id, vanish-count: vanish-count }))
)

(define-read-only (get-requirement-counter)
  (ok (var-get requirement-counter))
)

(define-read-only (get-total-vanished)
  (ok (var-get total-vanished))
)

(define-read-only (check-access (requirement-id uint) (user principal))
  (ok (has-modify-access requirement-id user))
)

;; Public Functions
(define-public (add-requirement (title (string-ascii 100)) (description (string-utf8 500)) (priority uint))
  (let
    (
      (new-id (+ (var-get requirement-counter) u1))
      (timestamp stacks-block-height)
    )
    (map-set requirements new-id
      {
        creator: tx-sender,
        title: title,
        description: description,
        priority: priority,
        detail-count: u0,
        vanished-detail-index: none,
        created-at: timestamp,
        updated-at: timestamp,
        is-active: true
      }
    )
    (var-set requirement-counter new-id)
    (ok new-id)
  )
)

(define-public (add-detail (requirement-id uint) (content (string-utf8 300)) (importance-level uint))
  (let
    (
      (requirement (unwrap! (map-get? requirements requirement-id) err-not-found))
      (current-detail-count (get detail-count requirement))
      (new-detail-index current-detail-count)
    )
    (asserts! (has-modify-access requirement-id tx-sender) err-unauthorized)
    (asserts! (get is-active requirement) err-not-found)
    
    (map-set requirement-details
      { requirement-id: requirement-id, detail-index: new-detail-index }
      {
        content: content,
        is-vanished: false,
        vanished-at: none,
        importance-level: importance-level
      }
    )
    
    (map-set requirements requirement-id
      (merge requirement {
        detail-count: (+ current-detail-count u1),
        updated-at: stacks-block-height
      })
    )
    
    (ok new-detail-index)
  )
)

(define-public (vanish-detail (requirement-id uint) (reason (string-utf8 200)))
  (let
    (
      (requirement (unwrap! (map-get? requirements requirement-id) err-not-found))
      (detail-count (get detail-count requirement))
      (vanished-index (get vanished-detail-index requirement))
    )
    (asserts! (has-modify-access requirement-id tx-sender) err-unauthorized)
    (asserts! (> detail-count u0) err-no-details)
    (asserts! (is-none vanished-index) err-already-vanished)
    
    (let
      (
        (target-index (calculate-vanish-index requirement-id detail-count))
        (detail (unwrap! (map-get? requirement-details { requirement-id: requirement-id, detail-index: target-index }) err-not-found))
        (current-vanished (var-get total-vanished))
      )
      (map-set requirement-details
        { requirement-id: requirement-id, detail-index: target-index }
        (merge detail {
          is-vanished: true,
          vanished-at: (some stacks-block-height)
        })
      )
      
      (map-set vanish-history
        { requirement-id: requirement-id, vanish-count: current-vanished }
        {
          detail-index: target-index,
          vanished-by: tx-sender,
          vanished-at: stacks-block-height,
          reason: reason
        }
      )
      
      (map-set requirements requirement-id
        (merge requirement {
          vanished-detail-index: (some target-index),
          updated-at: stacks-block-height
        })
      )
      
      (var-set total-vanished (+ current-vanished u1))
      (ok target-index)
    )
  )
)

(define-public (restore-requirement (requirement-id uint))
  (let
    (
      (requirement (unwrap! (map-get? requirements requirement-id) err-not-found))
      (vanished-index (unwrap! (get vanished-detail-index requirement) err-cannot-restore))
    )
    (asserts! (is-requirement-owner requirement-id tx-sender) err-owner-only)
    
    (let
      (
        (detail (unwrap! (map-get? requirement-details { requirement-id: requirement-id, detail-index: vanished-index }) err-not-found))
      )
      (map-set requirement-details
        { requirement-id: requirement-id, detail-index: vanished-index }
        (merge detail {
          is-vanished: false,
          vanished-at: none
        })
      )
      
      (map-set requirements requirement-id
        (merge requirement {
          vanished-detail-index: none,
          updated-at: stacks-block-height
        })
      )
      
      (ok true)
    )
  )
)

(define-public (grant-access (requirement-id uint) (user principal) (access-level uint))
  (begin
    (asserts! (is-requirement-owner requirement-id tx-sender) err-owner-only)
    (map-set requirement-access
      { requirement-id: requirement-id, user: user }
      { can-modify: true, access-level: access-level }
    )
    (ok true)
  )
)

(define-public (revoke-access (requirement-id uint) (user principal))
  (begin
    (asserts! (is-requirement-owner requirement-id tx-sender) err-owner-only)
    (map-set requirement-access
      { requirement-id: requirement-id, user: user }
      { can-modify: false, access-level: u0 }
    )
    (ok true)
  )
)

(define-public (deactivate-requirement (requirement-id uint))
  (let
    (
      (requirement (unwrap! (map-get? requirements requirement-id) err-not-found))
    )
    (asserts! (is-requirement-owner requirement-id tx-sender) err-owner-only)
    (map-set requirements requirement-id
      (merge requirement { is-active: false, updated-at: stacks-block-height })
    )
    (ok true)
  )
)

;; title: acceptance-criteria-vanisher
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

