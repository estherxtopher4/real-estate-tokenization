;; property-token
;; ERC-721 compatible NFT representing fractional real estate ownership
;; Each token represents a specific percentage of property ownership

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_TOKEN (err u101))
(define-constant ERR_TOKEN_EXISTS (err u102))
(define-constant ERR_INVALID_PERCENTAGE (err u103))
(define-constant ERR_PROPERTY_NOT_FOUND (err u104))
(define-constant ERR_INSUFFICIENT_FUNDS (err u105))
(define-constant ERR_TRANSFER_FAILED (err u106))
(define-constant ERR_INVALID_RECIPIENT (err u107))

;; data maps and vars
(define-map properties 
    { property-id: uint } 
    { 
        owner: principal,
        total-value: uint,
        total-tokens: uint,
        property-address: (string-ascii 256),
        property-type: (string-ascii 64),
        created-at: uint,
        is-active: bool
    }
)

(define-map token-ownership 
    { token-id: uint } 
    { 
        owner: principal,
        property-id: uint,
        ownership-percentage: uint,
        token-value: uint,
        created-at: uint
    }
)

(define-map property-tokens 
    { property-id: uint, owner: principal } 
    { token-count: uint }
)

(define-map user-tokens 
    { owner: principal } 
    { total-tokens: uint, properties: (list 100 uint) }
)

(define-map token-transfers 
    { token-id: uint } 
    { from: principal, to: principal, timestamp: uint, price: uint }
)

(define-data-var next-property-id uint u1)
(define-data-var next-token-id uint u1)
(define-data-var platform-fee uint u250) ;; 2.5% platform fee
(define-data-var total-properties uint u0)
(define-data-var total-tokens-minted uint u0)

;; private functions
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (is-property-owner (property-id uint))
    (match (map-get? properties { property-id: property-id })
        property (is-eq tx-sender (get owner property))
        false
    )
)

(define-private (is-token-owner (token-id uint))
    (match (map-get? token-ownership { token-id: token-id })
        token (is-eq tx-sender (get owner token))
        false
    )
)

(define-private (calculate-token-value (property-value uint) (ownership-percentage uint))
    (/ (* property-value ownership-percentage) u10000) ;; percentage in basis points
)

(define-private (update-user-token-count (user principal) (increment bool))
    (let (
        (current-data (default-to { total-tokens: u0, properties: (list) } 
                                  (map-get? user-tokens { owner: user })))
        (new-count (if increment 
                      (+ (get total-tokens current-data) u1)
                      (- (get total-tokens current-data) u1)))
    )
        (map-set user-tokens { owner: user } 
                 (merge current-data { total-tokens: new-count }))
        (ok true)
    )
)

;; public functions

;; Register a new property for tokenization
(define-public (register-property 
    (property-value uint) 
    (property-address (string-ascii 256)) 
    (property-type (string-ascii 64))
    (total-tokens uint)
)
    (let (
        (property-id (var-get next-property-id))
        (current-block u1)
    )
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (asserts! (> property-value u0) ERR_INVALID_TOKEN)
        (asserts! (> total-tokens u0) ERR_INVALID_TOKEN)
        (asserts! (< total-tokens u10000) ERR_INVALID_PERCENTAGE)
        
        (map-set properties 
            { property-id: property-id }
            {
                owner: tx-sender,
                total-value: property-value,
                total-tokens: total-tokens,
                property-address: property-address,
                property-type: property-type,
                created-at: current-block,
                is-active: true
            }
        )
        
        (var-set next-property-id (+ property-id u1))
        (var-set total-properties (+ (var-get total-properties) u1))
        
        (ok property-id)
    )
)

;; Mint tokens for a specific property
(define-public (mint-property-token 
    (property-id uint) 
    (recipient principal) 
    (ownership-percentage uint)
)
    (let (
        (token-id (var-get next-token-id))
        (current-block u1)
        (property-data (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
        (token-value (calculate-token-value (get total-value property-data) ownership-percentage))
    )
        (asserts! (is-property-owner property-id) ERR_UNAUTHORIZED)
        (asserts! (get is-active property-data) ERR_PROPERTY_NOT_FOUND)
        (asserts! (> ownership-percentage u0) ERR_INVALID_PERCENTAGE)
        (asserts! (<= ownership-percentage u10000) ERR_INVALID_PERCENTAGE)
        
        (map-set token-ownership 
            { token-id: token-id }
            {
                owner: recipient,
                property-id: property-id,
                ownership-percentage: ownership-percentage,
                token-value: token-value,
                created-at: current-block
            }
        )
        
        (unwrap! (update-user-token-count recipient true) ERR_TRANSFER_FAILED)
        
        (var-set next-token-id (+ token-id u1))
        (var-set total-tokens-minted (+ (var-get total-tokens-minted) u1))
        
        (ok token-id)
    )
)

;; Transfer token ownership
(define-public (transfer-token (token-id uint) (recipient principal) (price uint))
    (let (
        (token-data (unwrap! (map-get? token-ownership { token-id: token-id }) ERR_INVALID_TOKEN))
        (current-block u1)
    )
        (asserts! (is-token-owner token-id) ERR_UNAUTHORIZED)
        (asserts! (not (is-eq recipient tx-sender)) ERR_INVALID_RECIPIENT)
        
        ;; Record transfer
        (map-set token-transfers 
            { token-id: token-id }
            {
                from: tx-sender,
                to: recipient,
                timestamp: current-block,
                price: price
            }
        )
        
        ;; Update token ownership
        (map-set token-ownership 
            { token-id: token-id }
            (merge token-data { owner: recipient })
        )
        
        ;; Update user token counts
        (unwrap! (update-user-token-count tx-sender false) ERR_TRANSFER_FAILED)
        (unwrap! (update-user-token-count recipient true) ERR_TRANSFER_FAILED)
        
        (ok true)
    )
)

;; Get property information
(define-read-only (get-property-info (property-id uint))
    (map-get? properties { property-id: property-id })
)

;; Get token ownership information
(define-read-only (get-token-info (token-id uint))
    (map-get? token-ownership { token-id: token-id })
)

;; Get user's token count and properties
(define-read-only (get-user-portfolio (user principal))
    (map-get? user-tokens { owner: user })
)

;; Get token transfer history
(define-read-only (get-token-transfer-history (token-id uint))
    (map-get? token-transfers { token-id: token-id })
)

;; Get total platform statistics
(define-read-only (get-platform-stats)
    {
        total-properties: (var-get total-properties),
        total-tokens-minted: (var-get total-tokens-minted),
        platform-fee: (var-get platform-fee),
        next-property-id: (var-get next-property-id),
        next-token-id: (var-get next-token-id)
    }
)

;; Update platform fee (only contract owner)
(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (asserts! (<= new-fee u1000) ERR_INVALID_PERCENTAGE) ;; Max 10%
        (var-set platform-fee new-fee)
        (ok true)
    )
)

;; Deactivate property (only property owner)
(define-public (deactivate-property (property-id uint))
    (let (
        (property-data (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    )
        (asserts! (is-property-owner property-id) ERR_UNAUTHORIZED)
        (map-set properties 
            { property-id: property-id }
            (merge property-data { is-active: false })
        )
        (ok true)
    )
)
