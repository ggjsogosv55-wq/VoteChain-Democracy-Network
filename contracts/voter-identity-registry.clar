;; voter-identity-registry
;; Secure voter registration with identity verification while maintaining voting privacy
;; Manages voter registration, verification, and eligibility without compromising anonymity

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_VOTER_EXISTS (err u101))
(define-constant ERR_VOTER_NOT_FOUND (err u102))
(define-constant ERR_INVALID_STATUS (err u103))
(define-constant ERR_INVALID_VERIFICATION (err u104))
(define-constant ERR_REGISTRATION_CLOSED (err u105))
(define-constant ERR_INVALID_ADDRESS (err u106))
(define-constant ERR_VERIFICATION_FAILED (err u107))

;; Voter status constants
(define-constant STATUS_PENDING u0)
(define-constant STATUS_VERIFIED u1)
(define-constant STATUS_REJECTED u2)
(define-constant STATUS_SUSPENDED u3)

;; data vars
(define-data-var registration-open bool true)
(define-data-var total-registered-voters uint u0)
(define-data-var total-verified-voters uint u0)
(define-data-var admin-count uint u1)
(define-data-var verification-required bool true)

;; data maps
;; Main voter registry with privacy-preserving hash
(define-map voters 
  { voter-id: principal }
  { 
    identity-hash: (buff 32),
    status: uint,
    registration-block: uint,
    verification-block: (optional uint),
    verification-score: uint,
    eligibility-flags: uint,
    last-updated: uint
  }
)

;; Voter eligibility for specific elections
(define-map voter-eligibility
  { voter-id: principal, election-id: (buff 32) }
  { eligible: bool, verified-at: uint }
)

;; Admin principals for verification
(define-map admin-principals
  { admin: principal }
  { active: bool, permissions: uint }
)

;; Verification requests queue
(define-map verification-queue
  { request-id: uint }
  { 
    voter-id: principal,
    submitted-at: uint,
    verification-data-hash: (buff 32),
    priority: uint,
    processed: bool
  }
)

;; Privacy-preserving voter lookup by hash
(define-map identity-lookup
  { identity-hash: (buff 32) }
  { voter-id: principal, created-at: uint }
)

;; Registration statistics
(define-map registration-stats
  { period: uint }
  { registrations: uint, verifications: uint }
)

;; Data variable for request counter
(define-data-var next-request-id uint u1)

;; public functions

;; Register a new voter with identity verification
(define-public (register-voter (identity-hash (buff 32)) (verification-data-hash (buff 32)))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
  )
    ;; Check if registration is open
    (asserts! (var-get registration-open) ERR_REGISTRATION_CLOSED)
    ;; Check if voter already exists
    (asserts! (is-none (map-get? voters { voter-id: caller })) ERR_VOTER_EXISTS)
    ;; Check if identity hash is unique
    (asserts! (is-none (map-get? identity-lookup { identity-hash: identity-hash })) ERR_VOTER_EXISTS)
    ;; Validate identity hash (not empty)
    (asserts! (> (len identity-hash) u0) ERR_INVALID_VERIFICATION)
    
    ;; Register voter with pending status
    (map-set voters
      { voter-id: caller }
      {
        identity-hash: identity-hash,
        status: STATUS_PENDING,
        registration-block: current-block,
        verification-block: none,
        verification-score: u0,
        eligibility-flags: u1,
        last-updated: current-block
      }
    )
    
    ;; Add to identity lookup
    (map-set identity-lookup
      { identity-hash: identity-hash }
      { voter-id: caller, created-at: current-block }
    )
    
    ;; Add verification request if verification is required
    (if (var-get verification-required)
      (let ((request-id (var-get next-request-id)))
        (map-set verification-queue
          { request-id: request-id }
          {
            voter-id: caller,
            submitted-at: current-block,
            verification-data-hash: verification-data-hash,
            priority: u1,
            processed: false
          }
        )
        (var-set next-request-id (+ request-id u1))
        (var-set total-registered-voters (+ (var-get total-registered-voters) u1))
        (ok request-id)
      )
      ;; Auto-verify if verification not required
      (begin
        (map-set voters
          { voter-id: caller }
          {
            identity-hash: identity-hash,
            status: STATUS_VERIFIED,
            registration-block: current-block,
            verification-block: (some current-block),
            verification-score: u100,
            eligibility-flags: u1,
            last-updated: current-block
          }
        )
        (var-set total-verified-voters (+ (var-get total-verified-voters) u1))
        (var-set total-registered-voters (+ (var-get total-registered-voters) u1))
        (ok u0)
      )
    )
  )
)

;; Verify a voter (admin only)
(define-public (verify-voter (voter-id principal) (verification-score uint) (approved bool))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (voter-data (unwrap! (map-get? voters { voter-id: voter-id }) ERR_VOTER_NOT_FOUND))
  )
    ;; Check admin permissions
    (asserts! (is-admin caller) ERR_UNAUTHORIZED)
    ;; Check voter is in pending status
    (asserts! (is-eq (get status voter-data) STATUS_PENDING) ERR_INVALID_STATUS)
    
    ;; Update voter status based on approval
    (let (
      (new-status (if approved STATUS_VERIFIED STATUS_REJECTED))
    )
      (map-set voters
        { voter-id: voter-id }
        (merge voter-data {
          status: new-status,
          verification-block: (some current-block),
          verification-score: verification-score,
          last-updated: current-block
        })
      )
      
      ;; Update verified voter count if approved
      (if approved
        (var-set total-verified-voters (+ (var-get total-verified-voters) u1))
        true
      )
      
      (ok new-status)
    )
  )
)

;; Set voter eligibility for specific election
(define-public (set-election-eligibility (voter-id principal) (election-id (buff 32)) (eligible bool))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (voter-data (unwrap! (map-get? voters { voter-id: voter-id }) ERR_VOTER_NOT_FOUND))
  )
    ;; Check admin permissions
    (asserts! (is-admin caller) ERR_UNAUTHORIZED)
    ;; Check voter is verified
    (asserts! (is-eq (get status voter-data) STATUS_VERIFIED) ERR_INVALID_STATUS)
    
    (map-set voter-eligibility
      { voter-id: voter-id, election-id: election-id }
      { eligible: eligible, verified-at: current-block }
    )
    
    (ok eligible)
  )
)

;; Add admin (contract owner only)
(define-public (add-admin (new-admin principal) (permissions uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set admin-principals
      { admin: new-admin }
      { active: true, permissions: permissions }
    )
    (var-set admin-count (+ (var-get admin-count) u1))
    (ok true)
  )
)

;; Remove admin (contract owner only)
(define-public (remove-admin (admin principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (not (is-eq admin CONTRACT_OWNER)) ERR_UNAUTHORIZED)
    (map-delete admin-principals { admin: admin })
    (var-set admin-count (- (var-get admin-count) u1))
    (ok true)
  )
)

;; Toggle registration status (admin only)
(define-public (toggle-registration (open bool))
  (begin
    (asserts! (is-admin tx-sender) ERR_UNAUTHORIZED)
    (var-set registration-open open)
    (ok open)
  )
)

;; Update voter status (admin only)
(define-public (update-voter-status (voter-id principal) (new-status uint))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (voter-data (unwrap! (map-get? voters { voter-id: voter-id }) ERR_VOTER_NOT_FOUND))
  )
    ;; Check admin permissions
    (asserts! (is-admin caller) ERR_UNAUTHORIZED)
    ;; Validate status
    (asserts! (<= new-status STATUS_SUSPENDED) ERR_INVALID_STATUS)
    
    (map-set voters
      { voter-id: voter-id }
      (merge voter-data {
        status: new-status,
        last-updated: current-block
      })
    )
    
    (ok new-status)
  )
)

;; read only functions

;; Get voter information
(define-read-only (get-voter-info (voter-id principal))
  (map-get? voters { voter-id: voter-id })
)

;; Get voter eligibility for election
(define-read-only (get-election-eligibility (voter-id principal) (election-id (buff 32)))
  (map-get? voter-eligibility { voter-id: voter-id, election-id: election-id })
)

;; Check if voter is verified
(define-read-only (is-voter-verified (voter-id principal))
  (match (map-get? voters { voter-id: voter-id })
    voter-data (is-eq (get status voter-data) STATUS_VERIFIED)
    false
  )
)

;; Check if voter is eligible for election
(define-read-only (is-eligible-for-election (voter-id principal) (election-id (buff 32)))
  (and
    (is-voter-verified voter-id)
    (match (map-get? voter-eligibility { voter-id: voter-id, election-id: election-id })
      eligibility-data (get eligible eligibility-data)
      true ;; Default to eligible if no specific restriction
    )
  )
)

;; Get registration statistics
(define-read-only (get-registration-stats)
  {
    total-registered: (var-get total-registered-voters),
    total-verified: (var-get total-verified-voters),
    registration-open: (var-get registration-open),
    verification-required: (var-get verification-required)
  }
)

;; Get verification queue item
(define-read-only (get-verification-request (request-id uint))
  (map-get? verification-queue { request-id: request-id })
)

;; Check if address is admin
(define-read-only (is-admin (address principal))
  (if (is-eq address CONTRACT_OWNER)
    true
    (match (map-get? admin-principals { admin: address })
      admin-data (get active admin-data)
      false
    )
  )
)

;; Get admin info
(define-read-only (get-admin-info (admin principal))
  (map-get? admin-principals { admin: admin })
)

;; Lookup voter by identity hash (privacy-preserving)
(define-read-only (lookup-voter-by-hash (identity-hash (buff 32)))
  (map-get? identity-lookup { identity-hash: identity-hash })
)

;; private functions

;; Validate voter status
(define-private (is-valid-status (status uint))
  (<= status STATUS_SUSPENDED)
)

;; Calculate verification score based on multiple factors
(define-private (calculate-verification-score (voter-data (tuple (identity-hash (buff 32)) (status uint) (registration-block uint) (verification-block (optional uint)) (verification-score uint) (eligibility-flags uint) (last-updated uint))))
  (let (
    (base-score u50)
    (registration-bonus (if (> (get registration-block voter-data) u0) u25 u0))
    (verification-bonus (if (is-some (get verification-block voter-data)) u25 u0))
  )
    (+ base-score registration-bonus verification-bonus)
  )
)
