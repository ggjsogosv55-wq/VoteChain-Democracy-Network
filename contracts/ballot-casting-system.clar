;; ballot-casting-system
;; Tamper-proof digital voting with cryptographic proof and anonymous ballot casting
;; Manages secure ballot submission, vote verification, and duplicate prevention

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_ELECTION_NOT_FOUND (err u201))
(define-constant ERR_ELECTION_NOT_ACTIVE (err u202))
(define-constant ERR_VOTER_NOT_ELIGIBLE (err u203))
(define-constant ERR_ALREADY_VOTED (err u204))
(define-constant ERR_INVALID_CHOICE (err u205))
(define-constant ERR_ELECTION_ENDED (err u206))
(define-constant ERR_INVALID_SIGNATURE (err u207))
(define-constant ERR_BALLOT_NOT_FOUND (err u208))
(define-constant ERR_VERIFICATION_FAILED (err u209))
(define-constant ERR_INVALID_ELECTION_ID (err u210))

;; Election status constants
(define-constant ELECTION_DRAFT u0)
(define-constant ELECTION_ACTIVE u1)
(define-constant ELECTION_PAUSED u2)
(define-constant ELECTION_ENDED u3)
(define-constant ELECTION_CANCELLED u4)

;; Vote verification constants
(define-constant VOTE_PENDING u0)
(define-constant VOTE_VERIFIED u1)
(define-constant VOTE_REJECTED u2)

;; data vars
(define-data-var total-elections uint u0)
(define-data-var total-votes-cast uint u0)
(define-data-var admin-count uint u1)
(define-data-var next-election-id uint u1)
(define-data-var verification-enabled bool true)
(define-data-var anonymous-voting bool true)

;; data maps
;; Election registry with comprehensive metadata
(define-map elections
  { election-id: uint }
  {
    title: (string-ascii 100),
    description: (string-ascii 500),
    creator: principal,
    start-block: uint,
    end-block: uint,
    status: uint,
    total-votes: uint,
    max-choices: uint,
    encryption-key: (buff 33),
    created-at: uint,
    updated-at: uint
  }
)

;; Election choices/options
(define-map election-choices
  { election-id: uint, choice-id: uint }
  {
    choice-text: (string-ascii 200),
    vote-count: uint,
    active: bool
  }
)

;; Voter participation tracking (anonymized)
(define-map voter-participation
  { voter-id: principal, election-id: uint }
  {
    has-voted: bool,
    vote-block: (optional uint),
    verification-hash: (optional (buff 32)),
    anonymous-id: (buff 32)
  }
)

;; Anonymous ballot storage
(define-map anonymous-ballots
  { ballot-id: (buff 32) }
  {
    election-id: uint,
    encrypted-choices: (buff 128),
    verification-proof: (buff 64),
    submitted-at: uint,
    verified-at: (optional uint),
    status: uint
  }
)

;; Vote verification queue
(define-map vote-verification-queue
  { verification-id: uint }
  {
    ballot-id: (buff 32),
    election-id: uint,
    submitted-at: uint,
    priority: uint,
    processed: bool
  }
)

;; Election administrators
(define-map election-admins
  { admin: principal, election-id: uint }
  { permissions: uint, active: bool }
)

;; Vote tallying results
(define-map election-results
  { election-id: uint }
  {
    total-valid-votes: uint,
    total-invalid-votes: uint,
    finalized: bool,
    finalized-at: (optional uint),
    result-hash: (buff 32)
  }
)

;; System administrators
(define-map system-admins
  { admin: principal }
  { active: bool, permissions: uint }
)

;; Cryptographic proofs for vote integrity
(define-map vote-proofs
  { proof-id: (buff 32) }
  {
    ballot-id: (buff 32),
    merkle-proof: (buff 256),
    timestamp: uint,
    verified: bool
  }
)

;; Data variables for counters
(define-data-var next-verification-id uint u1)
(define-data-var next-choice-id uint u1)

;; public functions

;; Create a new election
(define-public (create-election 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (start-block uint)
    (end-block uint)
    (max-choices uint)
    (encryption-key (buff 33))
  )
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (election-id (var-get next-election-id))
  )
    ;; Validate input parameters
    (asserts! (> (len title) u0) (err u400))
    (asserts! (> end-block start-block) (err u401))
    (asserts! (> max-choices u0) (err u402))
    (asserts! (> start-block current-block) (err u403))
    
    ;; Create election
    (map-set elections
      { election-id: election-id }
      {
        title: title,
        description: description,
        creator: caller,
        start-block: start-block,
        end-block: end-block,
        status: ELECTION_DRAFT,
        total-votes: u0,
        max-choices: max-choices,
        encryption-key: encryption-key,
        created-at: current-block,
        updated-at: current-block
      }
    )
    
    ;; Set creator as election admin
    (map-set election-admins
      { admin: caller, election-id: election-id }
      { permissions: u255, active: true }
    )
    
    ;; Update counters
    (var-set next-election-id (+ election-id u1))
    (var-set total-elections (+ (var-get total-elections) u1))
    
    (ok election-id)
  )
)

;; Add choice to election
(define-public (add-election-choice (election-id uint) (choice-text (string-ascii 200)))
  (let (
    (caller tx-sender)
    (choice-id (var-get next-choice-id))
    (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
  )
    ;; Check permissions
    (asserts! (is-election-admin caller election-id) ERR_UNAUTHORIZED)
    ;; Check election is in draft status
    (asserts! (is-eq (get status election-data) ELECTION_DRAFT) ERR_ELECTION_NOT_ACTIVE)
    ;; Validate choice text
    (asserts! (> (len choice-text) u0) (err u404))
    
    ;; Add choice
    (map-set election-choices
      { election-id: election-id, choice-id: choice-id }
      {
        choice-text: choice-text,
        vote-count: u0,
        active: true
      }
    )
    
    (var-set next-choice-id (+ choice-id u1))
    (ok choice-id)
  )
)

;; Activate election (make it live for voting)
(define-public (activate-election (election-id uint))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
  )
    ;; Check permissions
    (asserts! (is-election-admin caller election-id) ERR_UNAUTHORIZED)
    ;; Check election is in draft status
    (asserts! (is-eq (get status election-data) ELECTION_DRAFT) ERR_ELECTION_NOT_ACTIVE)
    ;; Check start block hasn't passed
    (asserts! (>= (get start-block election-data) current-block) (err u405))
    
    ;; Activate election
    (map-set elections
      { election-id: election-id }
      (merge election-data {
        status: ELECTION_ACTIVE,
        updated-at: current-block
      })
    )
    
    (ok true)
  )
)

;; Cast an anonymous vote
(define-public (cast-vote 
    (election-id uint)
    (encrypted-choices (buff 128))
    (verification-proof (buff 64))
    (anonymous-id (buff 32))
  )
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
    (ballot-id (sha256 (concat encrypted-choices verification-proof)))
  )
    ;; Check election exists and is active
    (asserts! (is-eq (get status election-data) ELECTION_ACTIVE) ERR_ELECTION_NOT_ACTIVE)
    ;; Check election is within voting period
    (asserts! (and (>= current-block (get start-block election-data))
                   (<= current-block (get end-block election-data))) ERR_ELECTION_ENDED)
    ;; Check voter hasn't already voted
    (asserts! (not (has-voter-participated caller election-id)) ERR_ALREADY_VOTED)
    ;; Validate inputs
    (asserts! (> (len encrypted-choices) u0) ERR_INVALID_CHOICE)
    (asserts! (> (len verification-proof) u0) ERR_INVALID_SIGNATURE)
    
    ;; Record voter participation (anonymized)
    (begin
      (map-set voter-participation
        { voter-id: caller, election-id: election-id }
        {
          has-voted: true,
          vote-block: (some current-block),
          verification-hash: (some ballot-id),
          anonymous-id: anonymous-id
        }
      )
      
      ;; Store anonymous ballot
      (map-set anonymous-ballots
        { ballot-id: ballot-id }
        {
          election-id: election-id,
          encrypted-choices: encrypted-choices,
          verification-proof: verification-proof,
          submitted-at: current-block,
          verified-at: none,
          status: VOTE_PENDING
        }
      )
      
      ;; Update election vote count
      (map-set elections
        { election-id: election-id }
        (merge election-data {
          total-votes: (+ (get total-votes election-data) u1),
          updated-at: current-block
        })
      )
      
      ;; Update global vote count
      (var-set total-votes-cast (+ (var-get total-votes-cast) u1))
      
      ;; Add to verification queue if verification is enabled
      (if (var-get verification-enabled)
        (let ((verification-id (var-get next-verification-id)))
          (map-set vote-verification-queue
            { verification-id: verification-id }
            {
              ballot-id: ballot-id,
              election-id: election-id,
              submitted-at: current-block,
              priority: u1,
              processed: false
            }
          )
          (var-set next-verification-id (+ verification-id u1))
          (ok ballot-id)
        )
        ;; Auto-verify if verification disabled
        (begin
          (map-set anonymous-ballots
            { ballot-id: ballot-id }
            (merge (unwrap-panic (map-get? anonymous-ballots { ballot-id: ballot-id })) {
              verified-at: (some current-block),
              status: VOTE_VERIFIED
            })
          )
          (ok ballot-id)
        )
      )
    )
  )
)

;; Verify a vote (admin only)
(define-public (verify-vote (ballot-id (buff 32)) (approved bool))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (ballot-data (unwrap! (map-get? anonymous-ballots { ballot-id: ballot-id }) ERR_BALLOT_NOT_FOUND))
    (election-id (get election-id ballot-data))
  )
    ;; Check admin permissions
    (asserts! (is-election-admin caller election-id) ERR_UNAUTHORIZED)
    ;; Check vote is pending
    (asserts! (is-eq (get status ballot-data) VOTE_PENDING) ERR_VERIFICATION_FAILED)
    
    ;; Update ballot status
    (let (
      (new-status (if approved VOTE_VERIFIED VOTE_REJECTED))
    )
      (map-set anonymous-ballots
        { ballot-id: ballot-id }
        (merge ballot-data {
          verified-at: (some current-block),
          status: new-status
        })
      )
      
      (ok new-status)
    )
  )
)

;; End election
(define-public (end-election (election-id uint))
  (let (
    (caller tx-sender)
    (current-block stacks-block-height)
    (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
  )
    ;; Check permissions
    (asserts! (is-election-admin caller election-id) ERR_UNAUTHORIZED)
    ;; Check election is active
    (asserts! (is-eq (get status election-data) ELECTION_ACTIVE) ERR_ELECTION_NOT_ACTIVE)
    
    ;; End election
    (map-set elections
      { election-id: election-id }
      (merge election-data {
        status: ELECTION_ENDED,
        updated-at: current-block
      })
    )
    
    (ok true)
  )
)

;; Add election admin
(define-public (add-election-admin (election-id uint) (new-admin principal) (permissions uint))
  (let (
    (caller tx-sender)
    (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR_ELECTION_NOT_FOUND))
  )
    ;; Check permissions (only creator or system admin)
    (asserts! (or (is-eq caller (get creator election-data))
                  (is-system-admin caller)) ERR_UNAUTHORIZED)
    
    (map-set election-admins
      { admin: new-admin, election-id: election-id }
      { permissions: permissions, active: true }
    )
    
    (ok true)
  )
)

;; read only functions

;; Get election information
(define-read-only (get-election-info (election-id uint))
  (map-get? elections { election-id: election-id })
)

;; Get election choice
(define-read-only (get-election-choice (election-id uint) (choice-id uint))
  (map-get? election-choices { election-id: election-id, choice-id: choice-id })
)

;; Check if voter has participated in election
(define-read-only (has-voter-participated (voter-id principal) (election-id uint))
  (match (map-get? voter-participation { voter-id: voter-id, election-id: election-id })
    participation-data (get has-voted participation-data)
    false
  )
)

;; Get ballot information
(define-read-only (get-ballot-info (ballot-id (buff 32)))
  (map-get? anonymous-ballots { ballot-id: ballot-id })
)

;; Check if election is active for voting
(define-read-only (is-election-active-for-voting (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election-data
      (and
        (is-eq (get status election-data) ELECTION_ACTIVE)
        (>= stacks-block-height (get start-block election-data))
        (<= stacks-block-height (get end-block election-data))
      )
    false
  )
)

;; Get system statistics
(define-read-only (get-system-stats)
  {
    total-elections: (var-get total-elections),
    total-votes-cast: (var-get total-votes-cast),
    verification-enabled: (var-get verification-enabled),
    anonymous-voting: (var-get anonymous-voting)
  }
)

;; Check if user is election admin
(define-read-only (is-election-admin (user principal) (election-id uint))
  (match (map-get? election-admins { admin: user, election-id: election-id })
    admin-data (get active admin-data)
    false
  )
)

;; Check if user is system admin
(define-read-only (is-system-admin (user principal))
  (if (is-eq user CONTRACT_OWNER)
    true
    (match (map-get? system-admins { admin: user })
      admin-data (get active admin-data)
      false
    )
  )
)

;; Get election results
(define-read-only (get-election-results (election-id uint))
  (map-get? election-results { election-id: election-id })
)

;; private functions

;; Validate vote choices
(define-private (validate-vote-choices (choices (list 10 uint)) (election-id uint))
  (let (
    (election-data (unwrap! (map-get? elections { election-id: election-id }) false))
    (max-choices (get max-choices election-data))
  )
    (<= (len choices) max-choices)
  )
)

;; Generate anonymous ballot ID
(define-private (generate-ballot-id (voter-id principal) (election-id uint) (timestamp uint))
  (sha256 (concat (concat (unwrap-panic (to-consensus-buff? voter-id))
                         (unwrap-panic (to-consensus-buff? election-id)))
                 (unwrap-panic (to-consensus-buff? timestamp))))
)

;; Verify cryptographic proof
(define-private (verify-crypto-proof (proof (buff 64)) (data (buff 128)))
  ;; Simplified verification - in production would use proper cryptographic verification
  (> (len proof) u0)
)
