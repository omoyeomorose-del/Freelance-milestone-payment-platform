;; title: milestone-payment-handler
;; version: 1.0.0
;; summary: Automates milestone-based payments for freelancers with escrow and dispute resolution
;; description: Manages project lifecycle from escrow to payment release with automated milestone tracking

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-insufficient-funds (err u106))
(define-constant err-deadline-passed (err u107))
(define-constant err-already-approved (err u108))
(define-constant err-already-released (err u109))
(define-constant err-dispute-active (err u110))
(define-constant err-no-dispute (err u111))
(define-constant err-invalid-milestone (err u112))

;; Project status constants
(define-constant status-active u1)
(define-constant status-completed u2)
(define-constant status-disputed u3)
(define-constant status-cancelled u4)

;; Milestone status constants
(define-constant milestone-pending u1)
(define-constant milestone-submitted u2)
(define-constant milestone-approved u3)
(define-constant milestone-released u4)
(define-constant milestone-disputed u5)

;; Auto-release timeout (blocks)
(define-constant auto-release-timeout u1440) ;; ~10 days at 10 min/block

;; Data Variables
(define-data-var project-counter uint u0)
(define-data-var milestone-counter uint u0)

;; Data Maps

;; Project information
(define-map projects
  { project-id: uint }
  {
    client: principal,
    freelancer: principal,
    total-amount: uint,
    escrow-balance: uint,
    status: uint,
    created-at: uint,
    arbitrator: (optional principal)
  }
)

;; Milestone information
(define-map milestones
  { milestone-id: uint }
  {
    project-id: uint,
    description: (string-ascii 256),
    amount: uint,
    deadline: uint,
    status: uint,
    submitted-at: (optional uint),
    approved-at: (optional uint)
  }
)

;; Dispute information
(define-map disputes
  { dispute-id: uint }
  {
    milestone-id: uint,
    raised-by: principal,
    reason: (string-ascii 512),
    status: uint,
    created-at: uint,
    resolved-at: (optional uint),
    resolution: (optional (string-ascii 512))
  }
)

;; Project milestones mapping
(define-map project-milestones
  { project-id: uint, index: uint }
  { milestone-id: uint }
)

;; Milestone count per project
(define-map project-milestone-count
  { project-id: uint }
  { count: uint }
)

;; Private Functions

(define-private (is-project-client (project-id uint) (caller principal))
  (match (map-get? projects { project-id: project-id })
    project (is-eq (get client project) caller)
    false
  )
)

(define-private (is-project-freelancer (project-id uint) (caller principal))
  (match (map-get? projects { project-id: project-id })
    project (is-eq (get freelancer project) caller)
    false
  )
)

(define-private (is-project-arbitrator (project-id uint) (caller principal))
  (match (map-get? projects { project-id: project-id })
    project
      (match (get arbitrator project)
        arb (is-eq arb caller)
        false
      )
    false
  )
)

(define-private (get-milestone-project-id (milestone-id uint))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone (some (get project-id milestone))
    none
  )
)

;; Public Functions

;; Create a new project with escrow
(define-public (create-project 
    (freelancer principal)
    (total-amount uint)
    (arbitrator (optional principal)))
  (let
    (
      (project-id (+ (var-get project-counter) u1))
    )
    (asserts! (> total-amount u0) err-invalid-amount)
    (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
    
    (map-set projects
      { project-id: project-id }
      {
        client: tx-sender,
        freelancer: freelancer,
        total-amount: total-amount,
        escrow-balance: total-amount,
        status: status-active,
        created-at: stacks-block-height,
        arbitrator: arbitrator
      }
    )
    
    (map-set project-milestone-count
      { project-id: project-id }
      { count: u0 }
    )
    
    (var-set project-counter project-id)
    (ok project-id)
  )
)

;; Add milestone to project
(define-public (add-milestone
    (project-id uint)
    (description (string-ascii 256))
    (amount uint)
    (deadline uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (milestone-id (+ (var-get milestone-counter) u1))
      (count-data (unwrap! (map-get? project-milestone-count { project-id: project-id }) err-not-found))
      (current-count (get count count-data))
    )
    (asserts! (is-eq tx-sender (get client project)) err-unauthorized)
    (asserts! (is-eq (get status project) status-active) err-invalid-status)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> deadline stacks-block-height) err-deadline-passed)
    
    (map-set milestones
      { milestone-id: milestone-id }
      {
        project-id: project-id,
        description: description,
        amount: amount,
        deadline: deadline,
        status: milestone-pending,
        submitted-at: none,
        approved-at: none
      }
    )
    
    (map-set project-milestones
      { project-id: project-id, index: current-count }
      { milestone-id: milestone-id }
    )
    
    (map-set project-milestone-count
      { project-id: project-id }
      { count: (+ current-count u1) }
    )
    
    (var-set milestone-counter milestone-id)
    (ok milestone-id)
  )
)

;; Freelancer submits milestone deliverable
(define-public (submit-milestone (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get freelancer project)) err-unauthorized)
    (asserts! (is-eq (get status milestone) milestone-pending) err-invalid-status)
    (asserts! (<= stacks-block-height (get deadline milestone)) err-deadline-passed)
    
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: milestone-submitted,
        submitted-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; Client approves milestone
(define-public (approve-milestone (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get client project)) err-unauthorized)
    (asserts! (is-eq (get status milestone) milestone-submitted) err-invalid-status)
    
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: milestone-approved,
        approved-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; Release payment for approved milestone
(define-public (release-payment (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (amount (get amount milestone))
    )
    (asserts! 
      (or 
        (is-eq tx-sender (get client project))
        (is-eq tx-sender (get freelancer project))
      )
      err-unauthorized
    )
    (asserts! (is-eq (get status milestone) milestone-approved) err-invalid-status)
    (asserts! (>= (get escrow-balance project) amount) err-insufficient-funds)
    
    (try! (as-contract (stx-transfer? amount tx-sender (get freelancer project))))
    
    (map-set projects
      { project-id: project-id }
      (merge project {
        escrow-balance: (- (get escrow-balance project) amount)
      })
    )
    
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: milestone-released
      })
    )
    (ok true)
  )
)

;; Auto-release payment if client doesn't respond
(define-public (auto-release-payment (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (submitted-at (unwrap! (get submitted-at milestone) err-invalid-status))
      (amount (get amount milestone))
    )
    (asserts! (is-eq (get status milestone) milestone-submitted) err-invalid-status)
    (asserts! (>= (- stacks-block-height submitted-at) auto-release-timeout) err-unauthorized)
    (asserts! (>= (get escrow-balance project) amount) err-insufficient-funds)
    
    (try! (as-contract (stx-transfer? amount tx-sender (get freelancer project))))
    
    (map-set projects
      { project-id: project-id }
      (merge project {
        escrow-balance: (- (get escrow-balance project) amount)
      })
    )
    
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: milestone-released,
        approved-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; Raise dispute on milestone
(define-public (raise-dispute 
    (milestone-id uint)
    (reason (string-ascii 512)))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (dispute-id milestone-id)
    )
    (asserts! 
      (or
        (is-eq tx-sender (get client project))
        (is-eq tx-sender (get freelancer project))
      )
      err-unauthorized
    )
    (asserts! 
      (or
        (is-eq (get status milestone) milestone-submitted)
        (is-eq (get status milestone) milestone-approved)
      )
      err-invalid-status
    )
    
    (map-set disputes
      { dispute-id: dispute-id }
      {
        milestone-id: milestone-id,
        raised-by: tx-sender,
        reason: reason,
        status: status-disputed,
        created-at: stacks-block-height,
        resolved-at: none,
        resolution: none
      }
    )
    
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: milestone-disputed
      })
    )
    
    (map-set projects
      { project-id: project-id }
      (merge project {
        status: status-disputed
      })
    )
    (ok true)
  )
)

;; Arbitrator resolves dispute
(define-public (resolve-dispute
    (dispute-id uint)
    (award-to-freelancer bool)
    (resolution (string-ascii 512)))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (milestone-id (get milestone-id dispute))
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (amount (get amount milestone))
    )
    (asserts! (is-project-arbitrator project-id tx-sender) err-unauthorized)
    (asserts! (is-eq (get status dispute) status-disputed) err-invalid-status)
    
    (if award-to-freelancer
      (begin
        (try! (as-contract (stx-transfer? amount tx-sender (get freelancer project))))
        (map-set milestones
          { milestone-id: milestone-id }
          (merge milestone { status: milestone-released })
        )
      )
      (map-set milestones
        { milestone-id: milestone-id }
        (merge milestone { status: milestone-pending })
      )
    )
    
    (map-set disputes
      { dispute-id: dispute-id }
      (merge dispute {
        status: (if award-to-freelancer status-completed status-cancelled),
        resolved-at: (some stacks-block-height),
        resolution: (some resolution)
      })
    )
    
    (map-set projects
      { project-id: project-id }
      (merge project {
        status: status-active,
        escrow-balance: (if award-to-freelancer (- (get escrow-balance project) amount) (get escrow-balance project))
      })
    )
    (ok true)
  )
)

;; Cancel project and refund remaining escrow
(define-public (cancel-project (project-id uint))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (refund-amount (get escrow-balance project))
    )
    (asserts! (is-eq tx-sender (get client project)) err-unauthorized)
    (asserts! (is-eq (get status project) status-active) err-invalid-status)
    
    (if (> refund-amount u0)
      (try! (as-contract (stx-transfer? refund-amount tx-sender (get client project))))
      true
    )
    
    (map-set projects
      { project-id: project-id }
      (merge project {
        status: status-cancelled,
        escrow-balance: u0
      })
    )
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-project (project-id uint))
  (ok (map-get? projects { project-id: project-id }))
)

(define-read-only (get-milestone (milestone-id uint))
  (ok (map-get? milestones { milestone-id: milestone-id }))
)

(define-read-only (get-dispute (dispute-id uint))
  (ok (map-get? disputes { dispute-id: dispute-id }))
)

(define-read-only (get-project-milestone-count (project-id uint))
  (ok (map-get? project-milestone-count { project-id: project-id }))
)

(define-read-only (get-project-milestone (project-id uint) (index uint))
  (ok (map-get? project-milestones { project-id: project-id, index: index }))
)

(define-read-only (get-escrow-balance (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project (ok (get escrow-balance project))
    err-not-found
  )
)

(define-read-only (can-auto-release (milestone-id uint))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone
      (match (get submitted-at milestone)
        submitted
          (ok (and 
            (is-eq (get status milestone) milestone-submitted)
            (>= (- stacks-block-height submitted) auto-release-timeout)
          ))
        (ok false)
      )
    err-not-found
  )
)

