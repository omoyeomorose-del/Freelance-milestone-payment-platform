;; Freelance Milestone Payment Handler
;; Automates milestone-based payments with escrow and dispute resolution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-already-approved (err u104))
(define-constant err-not-ready (err u105))
(define-constant err-dispute-active (err u106))
(define-constant err-already-released (err u107))

;; Milestone status
(define-constant status-pending u1)
(define-constant status-submitted u2)
(define-constant status-approved u3)
(define-constant status-disputed u4)
(define-constant status-released u5)

;; Data Variables
(define-data-var project-counter uint u0)
(define-data-var milestone-counter uint u0)
(define-data-var dispute-counter uint u0)
(define-data-var platform-fee-percentage uint u250) ;; 2.5%

;; Data Maps

;; Projects
(define-map projects
    uint
    {
        client: principal,
        freelancer: principal,
        title: (string-ascii 256),
        total-amount: uint,
        created-at: uint,
        active: bool
    }
)

;; Milestones
(define-map milestones
    uint
    {
        project-id: uint,
        description: (string-ascii 512),
        amount: uint,
        deadline: uint,
        status: uint,
        deliverable-url: (optional (string-ascii 256)),
        submitted-at: (optional uint),
        approved-at: (optional uint),
        released: bool
    }
)

;; Disputes
(define-map disputes
    uint
    {
        milestone-id: uint,
        raised-by: principal,
        reason: (string-ascii 512),
        arbitrator: (optional principal),
        resolution: (optional (string-ascii 512)),
        resolved: bool,
        refund-percentage: uint,
        created-at: uint
    }
)

;; Arbitrators
(define-map arbitrators
    principal
    {
        active: bool,
        cases-resolved: uint
    }
)

;; Project milestones lookup
(define-map project-milestones
    uint
    (list 20 uint)
)

;; Read-only functions

(define-read-only (get-project (project-id uint))
    (map-get? projects project-id)
)

(define-read-only (get-milestone (milestone-id uint))
    (map-get? milestones milestone-id)
)

(define-read-only (get-dispute (dispute-id uint))
    (map-get? disputes dispute-id)
)

(define-read-only (get-project-milestones (project-id uint))
    (default-to (list) (map-get? project-milestones project-id))
)

;; Public functions

;; Register arbitrator
(define-public (register-arbitrator (arbitrator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set arbitrators arbitrator {active: true, cases-resolved: u0})
        (ok true)
    )
)

;; Create project
(define-public (create-project
    (freelancer principal)
    (title (string-ascii 256))
    (total-amount uint)
)
    (let
        (
            (project-id (+ (var-get project-counter) u1))
        )
        (asserts! (> total-amount u0) err-invalid-amount)
        
        (map-set projects project-id {
            client: tx-sender,
            freelancer: freelancer,
            title: title,
            total-amount: total-amount,
            created-at: stacks-block-height,
            active: true
        })
        
        (var-set project-counter project-id)
        (ok project-id)
    )
)

;; Add milestone
(define-public (add-milestone
    (project-id uint)
    (description (string-ascii 512))
    (amount uint)
    (deadline uint)
)
    (let
        (
            (project (unwrap! (map-get? projects project-id) err-not-found))
            (milestone-id (+ (var-get milestone-counter) u1))
        )
        (asserts! (is-eq tx-sender (get client project)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        
        (map-set milestones milestone-id {
            project-id: project-id,
            description: description,
            amount: amount,
            deadline: deadline,
            status: status-pending,
            deliverable-url: none,
            submitted-at: none,
            approved-at: none,
            released: false
        })
        
        (var-set milestone-counter milestone-id)
        (map-set project-milestones project-id 
            (unwrap! (as-max-len? (append (get-project-milestones project-id) milestone-id) u20) err-not-found))
        
        (ok milestone-id)
    )
)

;; Fund milestone
(define-public (fund-milestone (milestone-id uint))
    (let
        (
            (milestone (unwrap! (map-get? milestones milestone-id) err-not-found))
            (project (unwrap! (map-get? projects (get project-id milestone)) err-not-found))
        )
        (asserts! (is-eq tx-sender (get client project)) err-unauthorized)
        (asserts! (is-eq (get status milestone) status-pending) err-already-approved)
        
        ;; Transfer funds to escrow
        (try! (stx-transfer? (get amount milestone) tx-sender (as-contract tx-sender)))
        (ok true)
    )
)

;; Submit deliverable
(define-public (submit-deliverable
    (milestone-id uint)
    (deliverable-url (string-ascii 256))
)
    (let
        (
            (milestone (unwrap! (map-get? milestones milestone-id) err-not-found))
            (project (unwrap! (map-get? projects (get project-id milestone)) err-not-found))
        )
        (asserts! (is-eq tx-sender (get freelancer project)) err-unauthorized)
        (asserts! (is-eq (get status milestone) status-pending) err-already-approved)
        
        (map-set milestones milestone-id (merge milestone {
            status: status-submitted,
            deliverable-url: (some deliverable-url),
            submitted-at: (some stacks-block-height)
        }))
        (ok true)
    )
)

;; Approve milestone
(define-public (approve-milestone (milestone-id uint))
    (let
        (
            (milestone (unwrap! (map-get? milestones milestone-id) err-not-found))
            (project (unwrap! (map-get? projects (get project-id milestone)) err-not-found))
            (platform-fee (/ (* (get amount milestone) (var-get platform-fee-percentage)) u10000))
            (freelancer-amount (- (get amount milestone) platform-fee))
        )
        (asserts! (is-eq tx-sender (get client project)) err-unauthorized)
        (asserts! (is-eq (get status milestone) status-submitted) err-not-ready)
        (asserts! (not (get released milestone)) err-already-released)
        
        ;; Release payment
        (try! (as-contract (stx-transfer? platform-fee tx-sender contract-owner)))
        (try! (as-contract (stx-transfer? freelancer-amount tx-sender (get freelancer project))))
        
        (map-set milestones milestone-id (merge milestone {
            status: status-approved,
            approved-at: (some stacks-block-height),
            released: true
        }))
        (ok true)
    )
)

;; Auto-release after timeout
(define-public (auto-release-milestone (milestone-id uint))
    (let
        (
            (milestone (unwrap! (map-get? milestones milestone-id) err-not-found))
            (project (unwrap! (map-get? projects (get project-id milestone)) err-not-found))
            (platform-fee (/ (* (get amount milestone) (var-get platform-fee-percentage)) u10000))
            (freelancer-amount (- (get amount milestone) platform-fee))
        )
        (asserts! (is-eq (get status milestone) status-submitted) err-not-ready)
        (asserts! (>= stacks-block-height (+ (unwrap! (get submitted-at milestone) err-not-ready) u144)) err-not-ready) ;; 1 day timeout
        (asserts! (not (get released milestone)) err-already-released)
        
        ;; Auto-release payment
        (try! (as-contract (stx-transfer? platform-fee tx-sender contract-owner)))
        (try! (as-contract (stx-transfer? freelancer-amount tx-sender (get freelancer project))))
        
        (map-set milestones milestone-id (merge milestone {
            status: status-approved,
            approved-at: (some stacks-block-height),
            released: true
        }))
        (ok true)
    )
)

;; Raise dispute
(define-public (raise-dispute
    (milestone-id uint)
    (reason (string-ascii 512))
)
    (let
        (
            (milestone (unwrap! (map-get? milestones milestone-id) err-not-found))
            (project (unwrap! (map-get? projects (get project-id milestone)) err-not-found))
            (dispute-id (+ (var-get dispute-counter) u1))
        )
        (asserts! (or (is-eq tx-sender (get client project)) 
                      (is-eq tx-sender (get freelancer project))) err-unauthorized)
        (asserts! (is-eq (get status milestone) status-submitted) err-not-ready)
        (asserts! (not (get released milestone)) err-already-released)
        
        (map-set disputes dispute-id {
            milestone-id: milestone-id,
            raised-by: tx-sender,
            reason: reason,
            arbitrator: none,
            resolution: none,
            resolved: false,
            refund-percentage: u0,
            created-at: stacks-block-height
        })
        
        (map-set milestones milestone-id (merge milestone {status: status-disputed}))
        (var-set dispute-counter dispute-id)
        (ok dispute-id)
    )
)

;; Assign arbitrator
(define-public (assign-arbitrator (dispute-id uint) (arbitrator principal))
    (let
        (
            (dispute (unwrap! (map-get? disputes dispute-id) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-some (map-get? arbitrators arbitrator)) err-not-found)
        
        (map-set disputes dispute-id (merge dispute {arbitrator: (some arbitrator)}))
        (ok true)
    )
)

;; Resolve dispute
(define-public (resolve-dispute
    (dispute-id uint)
    (resolution (string-ascii 512))
    (refund-percentage uint)
)
    (let
        (
            (dispute (unwrap! (map-get? disputes dispute-id) err-not-found))
            (milestone (unwrap! (map-get? milestones (get milestone-id dispute)) err-not-found))
            (project (unwrap! (map-get? projects (get project-id milestone)) err-not-found))
            (arbitrator-principal (unwrap! (get arbitrator dispute) err-not-found))
            (refund-amount (/ (* (get amount milestone) refund-percentage) u100))
            (freelancer-amount (- (get amount milestone) refund-amount))
        )
        (asserts! (is-eq tx-sender arbitrator-principal) err-unauthorized)
        (asserts! (not (get resolved dispute)) err-already-approved)
        (asserts! (<= refund-percentage u100) err-invalid-amount)
        
        ;; Distribute funds
        (if (> refund-amount u0)
            (try! (as-contract (stx-transfer? refund-amount tx-sender (get client project))))
            true
        )
        (if (> freelancer-amount u0)
            (try! (as-contract (stx-transfer? freelancer-amount tx-sender (get freelancer project))))
            true
        )
        
        (map-set disputes dispute-id (merge dispute {
            resolution: (some resolution),
            resolved: true,
            refund-percentage: refund-percentage
        }))
        
        (map-set milestones (get milestone-id dispute) (merge milestone {
            status: status-released,
            released: true
        }))
        
        (ok true)
    )
)

;; title: milestone-payment-handler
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

