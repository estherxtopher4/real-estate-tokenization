;; rental-distribution
;; Automated rental income distribution to token holders
;; Proportional distribution based on ownership percentage

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_INSUFFICIENT_BALANCE (err u201))
(define-constant ERR_INVALID_AMOUNT (err u202))
(define-constant ERR_PROPERTY_NOT_FOUND (err u203))
(define-constant ERR_DISTRIBUTION_NOT_FOUND (err u204))
(define-constant ERR_ALREADY_CLAIMED (err u205))
(define-constant ERR_CLAIM_EXPIRED (err u206))
(define-constant ERR_NO_TOKENS (err u207))
(define-constant ERR_TRANSFER_FAILED (err u208))

;; data vars
(define-data-var next-distribution-id uint u1)
(define-data-var platform-fee-rate uint u250) ;; 2.5% platform fee
(define-data-var total-distributions uint u0)
(define-data-var total-distributed-amount uint u0)
(define-data-var claim-period-blocks uint u2016) ;; ~2 weeks in blocks

;; data maps
(define-map rental-distributions
    { distribution-id: uint }
    {
        property-id: uint,
        total-amount: uint,
        net-amount: uint,
        platform-fee: uint,
        created-at: uint,
        expires-at: uint,
        created-by: principal,
        is-active: bool
    }
)

(define-map property-monthly-income
    { property-id: uint, month: uint, year: uint }
    { 
        total-income: uint,
        distributions-count: uint,
        last-distribution-id: uint
    }
)

(define-map token-claims
    { distribution-id: uint, token-id: uint }
    {
        claimant: principal,
        token-ownership-percentage: uint,
        claim-amount: uint,
        claimed-at: uint,
        is-claimed: bool
    }
)

(define-map user-earnings
    { user: principal }
    {
        total-earned: uint,
        total-claims: uint,
        last-claim-date: uint
    }
)

(define-map property-earnings
    { property-id: uint }
    {
        total-distributed: uint,
        total-fees-collected: uint,
        distributions-count: uint,
        last-distribution-date: uint
    }
)

;; private functions
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (calculate-platform-fee (amount uint))
    (/ (* amount (var-get platform-fee-rate)) u10000)
)

(define-private (calculate-net-amount (gross-amount uint))
    (let (
        (fee (calculate-platform-fee gross-amount))
    )
        (- gross-amount fee)
    )
)

(define-private (get-current-month-year)
    (let (
        (current-block u1)
        ;; Approximate month/year calculation based on blocks
        (blocks-per-month u4320) ;; ~30 days * 144 blocks/day
        (months-since-genesis (/ current-block blocks-per-month))
        (year (+ u2024 (/ months-since-genesis u12)))
        (month (+ u1 (mod months-since-genesis u12)))
    )
        { month: month, year: year }
    )
)

(define-private (update-user-earnings (user principal) (amount uint))
    (let (
        (current-earnings (default-to { total-earned: u0, total-claims: u0, last-claim-date: u0 }
                                     (map-get? user-earnings { user: user })))
        (new-earnings {
            total-earned: (+ (get total-earned current-earnings) amount),
            total-claims: (+ (get total-claims current-earnings) u1),
            last-claim-date: u1
        })
    )
        (map-set user-earnings { user: user } new-earnings)
        (ok true)
    )
)

(define-private (update-property-earnings (property-id uint) (distributed-amount uint) (fee-amount uint))
    (let (
        (current-earnings (default-to { total-distributed: u0, total-fees-collected: u0, distributions-count: u0, last-distribution-date: u0 }
                                     (map-get? property-earnings { property-id: property-id })))
        (new-earnings {
            total-distributed: (+ (get total-distributed current-earnings) distributed-amount),
            total-fees-collected: (+ (get total-fees-collected current-earnings) fee-amount),
            distributions-count: (+ (get distributions-count current-earnings) u1),
            last-distribution-date: u1
        })
    )
        (map-set property-earnings { property-id: property-id } new-earnings)
        (ok true)
    )
)

;; public functions

;; Create a new rental distribution for a property
(define-public (create-distribution (property-id uint) (gross-amount uint))
    (let (
        (distribution-id (var-get next-distribution-id))
        (platform-fee (calculate-platform-fee gross-amount))
        (net-amount (calculate-net-amount gross-amount))
        (current-block u1)
        (expires-at (+ current-block (var-get claim-period-blocks)))
        (current-date (get-current-month-year))
    )
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (asserts! (> gross-amount u0) ERR_INVALID_AMOUNT)
        
        ;; Create distribution record
        (map-set rental-distributions
            { distribution-id: distribution-id }
            {
                property-id: property-id,
                total-amount: gross-amount,
                net-amount: net-amount,
                platform-fee: platform-fee,
                created-at: current-block,
                expires-at: expires-at,
                created-by: tx-sender,
                is-active: true
            }
        )
        
        ;; Update monthly income tracking
        (let (
            (current-monthly (default-to { total-income: u0, distributions-count: u0, last-distribution-id: u0 }
                                        (map-get? property-monthly-income 
                                                { property-id: property-id, 
                                                  month: (get month current-date), 
                                                  year: (get year current-date) })))
        )
            (map-set property-monthly-income
                { property-id: property-id, month: (get month current-date), year: (get year current-date) }
                {
                    total-income: (+ (get total-income current-monthly) gross-amount),
                    distributions-count: (+ (get distributions-count current-monthly) u1),
                    last-distribution-id: distribution-id
                }
            )
        )
        
        ;; Update global counters
        (var-set next-distribution-id (+ distribution-id u1))
        (var-set total-distributions (+ (var-get total-distributions) u1))
        (var-set total-distributed-amount (+ (var-get total-distributed-amount) gross-amount))
        
        ;; Update property earnings
        (unwrap! (update-property-earnings property-id net-amount platform-fee) ERR_TRANSFER_FAILED)
        
        (ok distribution-id)
    )
)

;; Claim rental distribution for a specific token
(define-public (claim-distribution (distribution-id uint) (token-id uint) (ownership-percentage uint))
    (let (
        (distribution-data (unwrap! (map-get? rental-distributions { distribution-id: distribution-id }) ERR_DISTRIBUTION_NOT_FOUND))
        (current-block u1)
        (claim-amount (/ (* (get net-amount distribution-data) ownership-percentage) u10000))
    )
        (asserts! (get is-active distribution-data) ERR_DISTRIBUTION_NOT_FOUND)
        (asserts! (<= current-block (get expires-at distribution-data)) ERR_CLAIM_EXPIRED)
        (asserts! (> ownership-percentage u0) ERR_NO_TOKENS)
        
        ;; Check if already claimed
        (asserts! (is-none (map-get? token-claims { distribution-id: distribution-id, token-id: token-id })) ERR_ALREADY_CLAIMED)
        
        ;; Record the claim
        (map-set token-claims
            { distribution-id: distribution-id, token-id: token-id }
            {
                claimant: tx-sender,
                token-ownership-percentage: ownership-percentage,
                claim-amount: claim-amount,
                claimed-at: current-block,
                is-claimed: true
            }
        )
        
        ;; Update user earnings
        (unwrap! (update-user-earnings tx-sender claim-amount) ERR_TRANSFER_FAILED)
        
        ;; Here you would typically transfer STX to the claimant
        ;; For this example, we'll just return the claim amount
        
        (ok claim-amount)
    )
)

;; Batch claim multiple distributions for a user
(define-public (batch-claim-distributions (claims (list 50 { distribution-id: uint, token-id: uint, ownership-percentage: uint })))
    (let (
        (results (map claim-single-distribution claims))
    )
        (ok results)
    )
)

(define-private (claim-single-distribution (claim { distribution-id: uint, token-id: uint, ownership-percentage: uint }))
    (claim-distribution (get distribution-id claim) (get token-id claim) (get ownership-percentage claim))
)

;; Get distribution information
(define-read-only (get-distribution-info (distribution-id uint))
    (map-get? rental-distributions { distribution-id: distribution-id })
)

;; Get claim information for a token in a distribution
(define-read-only (get-claim-info (distribution-id uint) (token-id uint))
    (map-get? token-claims { distribution-id: distribution-id, token-id: token-id })
)

;; Get user's total earnings
(define-read-only (get-user-earnings (user principal))
    (map-get? user-earnings { user: user })
)

;; Get property earnings summary
(define-read-only (get-property-earnings (property-id uint))
    (map-get? property-earnings { property-id: property-id })
)

;; Get monthly income for a property
(define-read-only (get-monthly-income (property-id uint) (month uint) (year uint))
    (map-get? property-monthly-income { property-id: property-id, month: month, year: year })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
    {
        total-distributions: (var-get total-distributions),
        total-distributed-amount: (var-get total-distributed-amount),
        platform-fee-rate: (var-get platform-fee-rate),
        claim-period-blocks: (var-get claim-period-blocks),
        next-distribution-id: (var-get next-distribution-id)
    }
)

;; Admin function to update platform fee rate
(define-public (update-platform-fee-rate (new-rate uint))
    (begin
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (asserts! (<= new-rate u1000) ERR_INVALID_AMOUNT) ;; Max 10%
        (var-set platform-fee-rate new-rate)
        (ok true)
    )
)

;; Admin function to update claim period
(define-public (update-claim-period (new-period-blocks uint))
    (begin
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (asserts! (>= new-period-blocks u144) ERR_INVALID_AMOUNT) ;; Min 1 day
        (asserts! (<= new-period-blocks u8640) ERR_INVALID_AMOUNT) ;; Max 60 days
        (var-set claim-period-blocks new-period-blocks)
        (ok true)
    )
)

;; Admin function to deactivate a distribution
(define-public (deactivate-distribution (distribution-id uint))
    (let (
        (distribution-data (unwrap! (map-get? rental-distributions { distribution-id: distribution-id }) ERR_DISTRIBUTION_NOT_FOUND))
    )
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (map-set rental-distributions
            { distribution-id: distribution-id }
            (merge distribution-data { is-active: false })
        )
        (ok true)
    )
)
