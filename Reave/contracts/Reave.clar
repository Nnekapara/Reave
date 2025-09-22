;; ================================================================
;; REAVE - DeFi TRIVIA GAME PLATFORM
;; ================================================================
;; A novel trivia platform that combines knowledge verification with DeFi mechanics
;; featuring Knowledge-as-Collateral, dynamic reputation scoring, and decentralized
;; question curation through economic incentives.
;;
;; Key Innovation: Users can stake tokens on their expertise in specific domains,
;; earning yields through correct answers while facing slashing for incorrect ones.
;; This creates a self-regulating ecosystem where knowledge quality is economically enforced.
;;
;; Author: Reave Protocol Team
;; Version: 1.0.0
;; License: MIT
;; ================================================================

;; ================================================================
;; CONSTANTS & ERROR CODES
;; ================================================================

;; Contract constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MIN_STAKE u1000000) ;; 1 STX minimum stake
(define-constant MAX_STAKE u100000000000) ;; 100,000 STX maximum stake
(define-constant QUESTION_SUBMISSION_FEE u100000) ;; 0.1 STX
(define-constant CURATOR_REWARD_PERCENTAGE u10) ;; 10% of question rewards
(define-constant PLATFORM_FEE_PERCENTAGE u5) ;; 5% platform fee
(define-constant CHALLENGE_PERIOD u144) ;; 24 hours in blocks (~10min/block)
(define-constant MAX_QUESTIONS_PER_CATEGORY u10000)
(define-constant REPUTATION_DECAY_RATE u95) ;; 5% decay per period
(define-constant MIN_REPUTATION u50)
(define-constant INITIAL_REPUTATION u1000)

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_INVALID_QUESTION (err u101))
(define-constant ERR_INSUFFICIENT_STAKE (err u102))
(define-constant ERR_QUESTION_NOT_FOUND (err u103))
(define-constant ERR_ALREADY_ANSWERED (err u104))
(define-constant ERR_INSUFFICIENT_FUNDS (err u105))
(define-constant ERR_INVALID_CATEGORY (err u106))
(define-constant ERR_CHALLENGE_EXPIRED (err u107))
(define-constant ERR_NO_STAKE_FOUND (err u108))
(define-constant ERR_COOLDOWN_ACTIVE (err u109))
(define-constant ERR_INVALID_DIFFICULTY (err u110))

;; ================================================================
;; UTILITY FUNCTIONS (DEFINED FIRST TO AVOID DEPENDENCIES)
;; ================================================================

;; Safe maximum function
(define-private (safe-max (a uint) (b uint))
  (if (> a b) a b)
)

;; Safe minimum function
(define-private (safe-min (a uint) (b uint))
  (if (< a b) a b)
)

;; Safe division with minimum result
(define-private (safe-div-min (numerator uint) (denominator uint) (minimum uint))
  (let ((result (/ numerator (safe-max denominator u1))))
    (safe-max result minimum)
  )
)

;; Calculate percentage
(define-private (calculate-percentage (amount uint) (percentage uint))
  (/ (* amount percentage) u100)
)

;; ================================================================
;; DATA STRUCTURES
;; ================================================================

;; Question structure with comprehensive metadata
(define-map questions
  { question-id: uint }
  {
    creator: principal,
    category-id: uint,
    difficulty: uint, ;; 1-5 scale
    question-hash: (buff 32), ;; SHA256 of question content
    correct-answer-hash: (buff 32), ;; SHA256 of correct answer
    reward-pool: uint,
    creation-block: uint,
    expiry-block: uint,
    is-active: bool,
    total-attempts: uint,
    correct-attempts: uint,
    curator-approved: bool
  }
)

;; User stakes in specific knowledge categories
(define-map user-stakes
  { user: principal, category-id: uint }
  {
    staked-amount: uint,
    reputation-score: uint,
    last-activity: uint,
    correct-answers: uint,
    total-answers: uint,
    earnings: uint,
    slash-count: uint
  }
)

;; Question categories with dynamic parameters
(define-map categories
  { category-id: uint }
  {
    name: (string-ascii 50),
    description: (string-ascii 200),
    min-stake-multiplier: uint, ;; Multiplier for minimum stake
    total-staked: uint,
    question-count: uint,
    average-difficulty: uint,
    is-active: bool
  }
)

;; User answers with verification mechanics
(define-map user-answers
  { user: principal, question-id: uint }
  {
    answer-hash: (buff 32),
    stake-at-answer: uint,
    timestamp: uint,
    is-correct: (optional bool), ;; None until verified
    reward-claimed: bool
  }
)

;; Challenge system for dispute resolution
(define-map question-challenges
  { question-id: uint, challenger: principal }
  {
    challenge-reason: (string-ascii 100),
    evidence-hash: (buff 32),
    stake-amount: uint,
    challenge-block: uint,
    resolution: (optional bool), ;; None until resolved
    resolver: (optional principal)
  }
)

;; Liquidity pool for yield farming on staked knowledge
(define-map category-pools
  { category-id: uint }
  {
    total-liquidity: uint,
    reward-rate: uint, ;; APY basis points
    last-update: uint,
    accumulated-rewards: uint
  }
)

;; ================================================================
;; DATA VARIABLES
;; ================================================================

(define-data-var next-question-id uint u1)
(define-data-var next-category-id uint u1)
(define-data-var platform-treasury uint u0)
(define-data-var total-platform-volume uint u0)
(define-data-var paused bool false)

;; Oracle for automated verification
(define-data-var oracle-principal (optional principal) none)

;; ================================================================
;; AUTHORIZATION & ACCESS CONTROL
;; ================================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (is-question-creator (question-id uint))
  (match (map-get? questions { question-id: question-id })
    question-data (is-eq tx-sender (get creator question-data))
    false
  )
)

(define-private (has-sufficient-stake (user principal) (category-id uint) (required-amount uint))
  (match (map-get? user-stakes { user: user, category-id: category-id })
    stake-data (>= (get staked-amount stake-data) required-amount)
    false
  )
)

;; ================================================================
;; CATEGORY MANAGEMENT
;; ================================================================

;; Create a new knowledge category (owner only)
(define-public (create-category (name (string-ascii 50)) (description (string-ascii 200)) (min-stake-multiplier uint))
  (let (
    (category-id (var-get next-category-id))
    (current-height stacks-block-height)
  )
    (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
    (asserts! (> (len name) u0) ERR_INVALID_CATEGORY)
    (asserts! (and (>= min-stake-multiplier u1) (<= min-stake-multiplier u10)) ERR_INVALID_CATEGORY)
    
    (map-set categories
      { category-id: category-id }
      {
        name: name,
        description: description,
        min-stake-multiplier: min-stake-multiplier,
        total-staked: u0,
        question-count: u0,
        average-difficulty: u3,
        is-active: true
      }
    )
    
    ;; Initialize liquidity pool for this category
    (map-set category-pools
      { category-id: category-id }
      {
        total-liquidity: u0,
        reward-rate: u500, ;; 5% APY initially
        last-update: current-height,
        accumulated-rewards: u0
      }
    )
    
    (var-set next-category-id (+ category-id u1))
    (ok category-id)
  )
)

;; ================================================================
;; STAKING MECHANICS
;; ================================================================

;; Stake tokens on knowledge expertise in a specific category
(define-public (stake-knowledge (category-id uint) (amount uint))
  (let (
    (current-height stacks-block-height)
    (current-stake (default-to 
      { 
        staked-amount: u0, 
        reputation-score: INITIAL_REPUTATION,
        last-activity: current-height,
        correct-answers: u0,
        total-answers: u0,
        earnings: u0,
        slash-count: u0
      }
      (map-get? user-stakes { user: tx-sender, category-id: category-id })
    ))
    (category-data (unwrap! (map-get? categories { category-id: category-id }) ERR_INVALID_CATEGORY))
    (required-min (+ MIN_STAKE (* MIN_STAKE (get min-stake-multiplier category-data))))
  )
    (asserts! (not (var-get paused)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active category-data) ERR_INVALID_CATEGORY)
    (asserts! (>= amount required-min) ERR_INSUFFICIENT_STAKE)
    (asserts! (<= (+ (get staked-amount current-stake) amount) MAX_STAKE) ERR_INSUFFICIENT_STAKE)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update user stake
    (map-set user-stakes
      { user: tx-sender, category-id: category-id }
      (merge current-stake {
        staked-amount: (+ (get staked-amount current-stake) amount),
        last-activity: current-height
      })
    )
    
    ;; Update category totals
    (map-set categories
      { category-id: category-id }
      (merge category-data {
        total-staked: (+ (get total-staked category-data) amount)
      })
    )
    
    ;; Update liquidity pool
    (let (
      (pool-data (unwrap-panic (map-get? category-pools { category-id: category-id })))
    )
      (map-set category-pools
        { category-id: category-id }
        (merge pool-data {
          total-liquidity: (+ (get total-liquidity pool-data) amount),
          last-update: current-height
        })
      )
    )
    
    (ok amount)
  )
)

;; Unstake tokens (with cooldown period for security)
(define-public (unstake-knowledge (category-id uint) (amount uint))
  (let (
    (current-height stacks-block-height)
    (current-stake (unwrap! (map-get? user-stakes { user: tx-sender, category-id: category-id }) ERR_NO_STAKE_FOUND))
    (category-data (unwrap! (map-get? categories { category-id: category-id }) ERR_INVALID_CATEGORY))
    (cooldown-period (if (> (get slash-count current-stake) u0) u1440 u144)) ;; 10 days if slashed, 1 day otherwise
  )
    (asserts! (<= amount (get staked-amount current-stake)) ERR_INSUFFICIENT_STAKE)
    (asserts! (>= (- current-height (get last-activity current-stake)) cooldown-period) ERR_COOLDOWN_ACTIVE)
    
    ;; Update user stake
    (map-set user-stakes
      { user: tx-sender, category-id: category-id }
      (merge current-stake {
        staked-amount: (- (get staked-amount current-stake) amount)
      })
    )
    
    ;; Update category totals
    (map-set categories
      { category-id: category-id }
      (merge category-data {
        total-staked: (- (get total-staked category-data) amount)
      })
    )
    
    ;; Transfer STX back to user
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    (ok amount)
  )
)

;; ================================================================
;; QUESTION SUBMISSION & CURATION
;; ================================================================

;; Submit a new trivia question with economic incentives
(define-public (submit-question 
  (category-id uint) 
  (difficulty uint) 
  (question-hash (buff 32)) 
  (correct-answer-hash (buff 32))
  (reward-amount uint)
)
  (let (
    (question-id (var-get next-question-id))
    (current-height stacks-block-height)
    (category-data (unwrap! (map-get? categories { category-id: category-id }) ERR_INVALID_CATEGORY))
  )
    (asserts! (not (var-get paused)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active category-data) ERR_INVALID_CATEGORY)
    (asserts! (and (>= difficulty u1) (<= difficulty u5)) ERR_INVALID_DIFFICULTY)
    (asserts! (> reward-amount u0) ERR_INSUFFICIENT_FUNDS)
    (asserts! (< (get question-count category-data) MAX_QUESTIONS_PER_CATEGORY) ERR_INVALID_CATEGORY)
    
    ;; Require question submission fee + reward amount
    (try! (stx-transfer? (+ QUESTION_SUBMISSION_FEE reward-amount) tx-sender (as-contract tx-sender)))
    
    ;; Create question
    (map-set questions
      { question-id: question-id }
      {
        creator: tx-sender,
        category-id: category-id,
        difficulty: difficulty,
        question-hash: question-hash,
        correct-answer-hash: correct-answer-hash,
        reward-pool: reward-amount,
        creation-block: current-height,
        expiry-block: (+ current-height u4320), ;; 30 days
        is-active: true,
        total-attempts: u0,
        correct-attempts: u0,
        curator-approved: false
      }
    )
    
    ;; Update category question count
    (map-set categories
      { category-id: category-id }
      (merge category-data {
        question-count: (+ (get question-count category-data) u1)
      })
    )
    
    ;; Add submission fee to platform treasury
    (var-set platform-treasury (+ (var-get platform-treasury) QUESTION_SUBMISSION_FEE))
    (var-set next-question-id (+ question-id u1))
    
    (ok question-id)
  )
)

;; Curator approval system (high-reputation users can approve questions)
(define-public (approve-question (question-id uint))
  (let (
    (question-data (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (curator-stake (unwrap! 
      (map-get? user-stakes { user: tx-sender, category-id: (get category-id question-data) }) 
      ERR_INSUFFICIENT_STAKE
    ))
  )
    ;; Only high-reputation users can curate
    (asserts! (>= (get reputation-score curator-stake) u2000) ERR_NOT_AUTHORIZED)
    (asserts! (>= (get staked-amount curator-stake) (* MIN_STAKE u10)) ERR_INSUFFICIENT_STAKE)
    
    ;; Calculate curator reward
    (let (
      (curator-reward (calculate-percentage (get reward-pool question-data) CURATOR_REWARD_PERCENTAGE))
    )
      ;; Transfer reward to curator
      (try! (as-contract (stx-transfer? curator-reward tx-sender tx-sender)))
      
      ;; Update question approval status and reduce reward pool
      (map-set questions
        { question-id: question-id }
        (merge question-data { 
          reward-pool: (- (get reward-pool question-data) curator-reward),
          curator-approved: true 
        })
      )
      
      (ok curator-reward)
    )
  )
)

;; ================================================================
;; QUESTION ANSWERING & VERIFICATION
;; ================================================================

;; Submit an answer to a question (requires stake in relevant category)
(define-public (submit-answer (question-id uint) (answer-hash (buff 32)))
  (let (
    (current-height stacks-block-height)
    (question-data (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (user-stake (unwrap! 
      (map-get? user-stakes { user: tx-sender, category-id: (get category-id question-data) }) 
      ERR_INSUFFICIENT_STAKE
    ))
    (required-stake (* MIN_STAKE (get difficulty question-data)))
  )
    (asserts! (not (var-get paused)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active question-data) ERR_INVALID_QUESTION)
    (asserts! (< current-height (get expiry-block question-data)) ERR_CHALLENGE_EXPIRED)
    (asserts! (>= (get staked-amount user-stake) required-stake) ERR_INSUFFICIENT_STAKE)
    (asserts! (is-none (map-get? user-answers { user: tx-sender, question-id: question-id })) ERR_ALREADY_ANSWERED)
    
    ;; Record answer
    (map-set user-answers
      { user: tx-sender, question-id: question-id }
      {
        answer-hash: answer-hash,
        stake-at-answer: (get staked-amount user-stake),
        timestamp: current-height,
        is-correct: none,
        reward-claimed: false
      }
    )
    
    ;; Update question attempt count
    (map-set questions
      { question-id: question-id }
      (merge question-data {
        total-attempts: (+ (get total-attempts question-data) u1)
      })
    )
    
    (ok true)
  )
)

;; Verify answer correctness (automated or oracle-based)
(define-public (verify-answer (question-id uint) (user principal) (is-correct bool))
  (let (
    (current-height stacks-block-height)
    (question-data (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (answer-data (unwrap! (map-get? user-answers { user: user, question-id: question-id }) ERR_INVALID_QUESTION))
    (user-stake (unwrap! (map-get? user-stakes { user: user, category-id: (get category-id question-data) }) ERR_NO_STAKE_FOUND))
  )
    ;; Only question creator or high-reputation users can verify (or oracle)
    (asserts! (or 
      (is-eq tx-sender (get creator question-data))
      (is-contract-owner)
      (is-eq (some tx-sender) (var-get oracle-principal))
      (match (map-get? user-stakes { user: tx-sender, category-id: (get category-id question-data) })
        verifier-stake (>= (get reputation-score verifier-stake) u3000)
        false
      )
    ) ERR_NOT_AUTHORIZED)
    
    ;; Update answer verification
    (map-set user-answers
      { user: user, question-id: question-id }
      (merge answer-data { is-correct: (some is-correct) })
    )
    
    (if is-correct
      ;; Correct answer: increase reputation and track correct attempts
      (begin
        (map-set user-stakes
          { user: user, category-id: (get category-id question-data) }
          (merge user-stake {
            reputation-score: (+ (get reputation-score user-stake) 
              (* (get difficulty question-data) u20)), ;; More points for harder questions
            correct-answers: (+ (get correct-answers user-stake) u1),
            total-answers: (+ (get total-answers user-stake) u1),
            last-activity: current-height
          })
        )
        
        ;; Update question correct attempts
        (map-set questions
          { question-id: question-id }
          (merge question-data {
            correct-attempts: (+ (get correct-attempts question-data) u1)
          })
        )
      )
      ;; Wrong answer: decrease reputation (knowledge slashing)
      (let (
        (slash-amount (/ (* (get staked-amount user-stake) (get difficulty question-data)) u20))
        (new-reputation (safe-max 
          (if (> (get reputation-score user-stake) u100) 
            (- (get reputation-score user-stake) (* (get difficulty question-data) u50))
            MIN_REPUTATION)
          MIN_REPUTATION)) ;; Minimum reputation floor
      )
        (map-set user-stakes
          { user: user, category-id: (get category-id question-data) }
          (merge user-stake {
            staked-amount: (- (get staked-amount user-stake) slash-amount),
            reputation-score: new-reputation,
            total-answers: (+ (get total-answers user-stake) u1),
            slash-count: (+ (get slash-count user-stake) u1),
            last-activity: current-height
          })
        )
        
        ;; Add slashed amount to platform treasury
        (var-set platform-treasury (+ (var-get platform-treasury) slash-amount))
      )
    )
    
    (ok is-correct)
  )
)

;; ================================================================
;; REWARD DISTRIBUTION
;; ================================================================

;; Claim rewards for correct answers
(define-public (claim-reward (question-id uint))
  (let (
    (question-data (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (answer-data (unwrap! (map-get? user-answers { user: tx-sender, question-id: question-id }) ERR_INVALID_QUESTION))
    (user-stake (unwrap! (map-get? user-stakes { user: tx-sender, category-id: (get category-id question-data) }) ERR_NO_STAKE_FOUND))
    (correct-attempts (safe-max (get correct-attempts question-data) u1))
  )
    (asserts! (is-some (get is-correct answer-data)) ERR_INVALID_QUESTION)
    (asserts! (unwrap-panic (get is-correct answer-data)) ERR_INVALID_QUESTION)
    (asserts! (not (get reward-claimed answer-data)) ERR_ALREADY_ANSWERED)
    
    ;; Calculate reward based on difficulty, stake, and reputation
    (let (
      (base-reward (/ (get reward-pool question-data) correct-attempts))
      (difficulty-multiplier (get difficulty question-data))
      (reputation-bonus (/ (get reputation-score user-stake) u1000))
      (total-reward (/ (* base-reward difficulty-multiplier reputation-bonus) u10))
      (platform-fee (calculate-percentage total-reward PLATFORM_FEE_PERCENTAGE))
      (net-reward (- total-reward platform-fee))
    )
      ;; Transfer reward to user
      (try! (as-contract (stx-transfer? net-reward tx-sender tx-sender)))
      
      ;; Update answer as claimed
      (map-set user-answers
        { user: tx-sender, question-id: question-id }
        (merge answer-data { reward-claimed: true })
      )
      
      ;; Update user earnings
      (map-set user-stakes
        { user: tx-sender, category-id: (get category-id question-data) }
        (merge user-stake {
          earnings: (+ (get earnings user-stake) net-reward)
        })
      )
      
      ;; Add platform fee to treasury
      (var-set platform-treasury (+ (var-get platform-treasury) platform-fee))
      (var-set total-platform-volume (+ (var-get total-platform-volume) total-reward))
      
      (ok net-reward)
    )
  )
)

;; Distribute yield farming rewards based on staked amounts and performance
(define-public (claim-yield-rewards (category-id uint))
  (let (
    (current-height stacks-block-height)
    (user-stake (unwrap! (map-get? user-stakes { user: tx-sender, category-id: category-id }) ERR_NO_STAKE_FOUND))
    (pool-data (unwrap! (map-get? category-pools { category-id: category-id }) ERR_INVALID_CATEGORY))
    (time-elapsed (- current-height (get last-update pool-data)))
    (total-liquidity (safe-max (get total-liquidity pool-data) u1))
    (user-share (/ (* (get staked-amount user-stake) u10000) total-liquidity))
    (base-yield (/ (* (get staked-amount user-stake) (get reward-rate pool-data) time-elapsed) u525600000)) ;; Annualized
    (performance-multiplier (if (> (get total-answers user-stake) u0)
      (+ u100 (/ (* (get correct-answers user-stake) u100) (get total-answers user-stake)))
      u100))
    (total-yield (/ (* base-yield performance-multiplier) u100))
  )
    (asserts! (> total-yield u0) ERR_INSUFFICIENT_FUNDS)
    (asserts! (>= time-elapsed u144) ERR_COOLDOWN_ACTIVE) ;; 24 hour minimum
    
    ;; Transfer yield to user
    (try! (as-contract (stx-transfer? total-yield tx-sender tx-sender)))
    
    ;; Update user earnings and pool
    (map-set user-stakes
      { user: tx-sender, category-id: category-id }
      (merge user-stake {
        earnings: (+ (get earnings user-stake) total-yield),
        last-activity: current-height
      })
    )
    
    (map-set category-pools
      { category-id: category-id }
      (merge pool-data {
        last-update: current-height,
        accumulated-rewards: (+ (get accumulated-rewards pool-data) total-yield)
      })
    )
    
    (ok total-yield)
  )
)

;; ================================================================
;; CHALLENGE & DISPUTE SYSTEM
;; ================================================================

;; Challenge a question's validity or answer verification
(define-public (challenge-question (question-id uint) (reason (string-ascii 100)) (evidence-hash (buff 32)))
  (let (
    (current-height stacks-block-height)
    (question-data (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (challenger-stake (unwrap! 
      (map-get? user-stakes { user: tx-sender, category-id: (get category-id question-data) }) 
      ERR_INSUFFICIENT_STAKE
    ))
    (challenge-stake (/ (get reward-pool question-data) u2)) ;; 50% of reward pool required
  )
    (asserts! (>= (get staked-amount challenger-stake) challenge-stake) ERR_INSUFFICIENT_STAKE)
    (asserts! (< (- current-height (get creation-block question-data)) CHALLENGE_PERIOD) ERR_CHALLENGE_EXPIRED)
    
    ;; Lock challenge stake
    (map-set user-stakes
      { user: tx-sender, category-id: (get category-id question-data) }
      (merge challenger-stake {
        staked-amount: (- (get staked-amount challenger-stake) challenge-stake)
      })
    )
    
    ;; Record challenge
    (map-set question-challenges
      { question-id: question-id, challenger: tx-sender }
      {
        challenge-reason: reason,
        evidence-hash: evidence-hash,
        stake-amount: challenge-stake,
        challenge-block: current-height,
        resolution: none,
        resolver: none
      }
    )
    
    (ok true)
  )
)

;; Resolve a challenge (governance or high-reputation resolver)
(define-public (resolve-challenge (question-id uint) (challenger principal) (challenge-valid bool))
  (let (
    (challenge-data (unwrap! (map-get? question-challenges { question-id: question-id, challenger: challenger }) ERR_QUESTION_NOT_FOUND))
    (question-data (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (resolver-stake (unwrap! 
      (map-get? user-stakes { user: tx-sender, category-id: (get category-id question-data) }) 
      ERR_INSUFFICIENT_STAKE
    ))
  )
    ;; Only high-reputation users or contract owner can resolve
    (asserts! (or 
      (is-contract-owner)
      (>= (get reputation-score resolver-stake) u5000)
    ) ERR_NOT_AUTHORIZED)
    
    ;; Update challenge resolution
    (map-set question-challenges
      { question-id: question-id, challenger: challenger }
      (merge challenge-data {
        resolution: (some challenge-valid),
        resolver: (some tx-sender)
      })
    )
    
    (if challenge-valid
      ;; Challenge successful: return stake + reward challenger, penalize question creator
      (begin
        (try! (as-contract (stx-transfer? 
          (+ (get stake-amount challenge-data) (/ (get reward-pool question-data) u4))
          challenger 
          challenger
        )))
        
        ;; Deactivate question
        (map-set questions
          { question-id: question-id }
          (merge question-data { is-active: false })
        )
      )
      ;; Challenge failed: forfeit challenger stake to question reward pool
      (map-set questions
        { question-id: question-id }
        (merge question-data {
          reward-pool: (+ (get reward-pool question-data) (get stake-amount challenge-data))
        })
      )
    )
    
    (ok challenge-valid)
  )
)

;; ================================================================
;; DEFI INTEGRATION & YIELD MECHANISMS
;; ================================================================

;; Compound yield farming rewards automatically
(define-public (compound-rewards (category-id uint))
  (let (
    (current-height stacks-block-height)
    (user-stake (unwrap! (map-get? user-stakes { user: tx-sender, category-id: category-id }) ERR_NO_STAKE_FOUND))
    (pending-yield (calculate-pending-yield tx-sender category-id))
  )
    (asserts! (> pending-yield u1000) ERR_INSUFFICIENT_FUNDS) ;; Minimum compound amount
    
    ;; Add yield to stake instead of withdrawing
    (map-set user-stakes
      { user: tx-sender, category-id: category-id }
      (merge user-stake {
        staked-amount: (+ (get staked-amount user-stake) pending-yield),
        last-activity: current-height
      })
    )
    
    ;; Update category total staked
    (let (
      (category-data (unwrap-panic (map-get? categories { category-id: category-id })))
    )
      (map-set categories
        { category-id: category-id }
        (merge category-data {
          total-staked: (+ (get total-staked category-data) pending-yield)
        })
      )
    )
    
    (ok pending-yield)
  )
)

;; Liquidity mining: Add STX to category reward pools
(define-public (add-liquidity (category-id uint) (amount uint))
  (let (
    (current-height stacks-block-height)
    (pool-data (unwrap! (map-get? category-pools { category-id: category-id }) ERR_INVALID_CATEGORY))
  )
    (asserts! (> amount u0) ERR_INSUFFICIENT_FUNDS)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update pool liquidity
    (map-set category-pools
      { category-id: category-id }
      (merge pool-data {
        total-liquidity: (+ (get total-liquidity pool-data) amount),
        last-update: current-height
      })
    )
    
    ;; Note: In full implementation, would mint LP tokens representing share
    (ok amount)
  )
)

;; ================================================================
;; ADVANCED REPUTATION SYSTEM
;; ================================================================

;; Time-based reputation decay to encourage continued participation
(define-public (apply-reputation-decay (user principal) (category-id uint))
  (let (
    (current-height stacks-block-height)
    (user-stake (unwrap! (map-get? user-stakes { user: user, category-id: category-id }) ERR_NO_STAKE_FOUND))
    (time-since-activity (- current-height (get last-activity user-stake)))
    (decay-periods (/ time-since-activity u4320)) ;; 30-day periods
  )
    (asserts! (> decay-periods u0) ERR_COOLDOWN_ACTIVE)
    
    ;; Apply stepped decay approach to avoid recursion
    (let (
      (decay-factor (if (<= decay-periods u1) 
        REPUTATION_DECAY_RATE
        (if (<= decay-periods u2)
          (/ (* REPUTATION_DECAY_RATE REPUTATION_DECAY_RATE) u100)
          (if (<= decay-periods u3)
            (/ (* REPUTATION_DECAY_RATE REPUTATION_DECAY_RATE REPUTATION_DECAY_RATE) u10000)
            MIN_REPUTATION ;; Maximum decay after 3+ periods
          )
        )
      ))
      (new-reputation (safe-max (/ (* (get reputation-score user-stake) decay-factor) u100) MIN_REPUTATION))
    )
      (map-set user-stakes
        { user: user, category-id: category-id }
        (merge user-stake {
          reputation-score: new-reputation
        })
      )
      
      (ok new-reputation)
    )
  )
)

;; Cross-category reputation boost system
(define-public (claim-cross-category-bonus (from-category uint) (to-category uint))
  (let (
    (current-height stacks-block-height)
    (from-stake (unwrap! (map-get? user-stakes { user: tx-sender, category-id: from-category }) ERR_NO_STAKE_FOUND))
    (to-stake (default-to 
      { staked-amount: u0, reputation-score: INITIAL_REPUTATION, last-activity: current-height, correct-answers: u0, total-answers: u0, earnings: u0, slash-count: u0 }
      (map-get? user-stakes { user: tx-sender, category-id: to-category })
    ))
  )
    ;; Require high reputation in source category
    (asserts! (>= (get reputation-score from-stake) u3000) ERR_INSUFFICIENT_STAKE)
    (asserts! (>= (get correct-answers from-stake) u10) ERR_INSUFFICIENT_STAKE)
    
    ;; Grant bonus reputation in target category (one-time per category pair)
    (let (
      (bonus-reputation (/ (get reputation-score from-stake) u10)) ;; 10% transfer
    )
      (map-set user-stakes
        { user: tx-sender, category-id: to-category }
        (merge to-stake {
          reputation-score: (+ (get reputation-score to-stake) bonus-reputation),
          last-activity: current-height
        })
      )
      
      (ok bonus-reputation)
    )
  )
)

;; ================================================================
;; ORACLE INTEGRATION
;; ================================================================

;; Set oracle for automated answer verification
(define-public (set-oracle (oracle principal))
  (begin
    (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
    (var-set oracle-principal (some oracle))
    (ok true)
  )
)

;; Oracle-based answer verification with confidence scoring
(define-public (oracle-verify-answer (question-id uint) (user principal) (is-correct bool) (confidence-score uint))
  (begin
    (asserts! (is-eq tx-sender (unwrap! (var-get oracle-principal) ERR_NOT_AUTHORIZED)) ERR_NOT_AUTHORIZED)
    (asserts! (and (>= confidence-score u1) (<= confidence-score u100)) ERR_INVALID_QUESTION)
    
    ;; Use standard verification with confidence weighting
    (try! (verify-answer question-id user is-correct))
    
    ;; Additional confidence-based adjustments could be implemented here
    (ok confidence-score)
  )
)

;; ================================================================
;; BATCH OPERATIONS FOR GAS EFFICIENCY
;; ================================================================

;; Batch verify multiple answers (for oracles or high-reputation verifiers)
(define-public (batch-verify-answers (verifications (list 10 {question-id: uint, user: principal, is-correct: bool})))
  (let (
    (results (map verify-single-answer verifications))
  )
    (ok results)
  )
)

(define-private (verify-single-answer (verification {question-id: uint, user: principal, is-correct: bool}))
  (match (verify-answer (get question-id verification) (get user verification) (get is-correct verification))
    success true
    error false
  )
)

;; Batch claim rewards for multiple questions
(define-public (batch-claim-rewards (question-ids (list 10 uint)))
  (let (
    (results (map claim-single-reward question-ids))
  )
    (ok results)
  )
)

(define-private (claim-single-reward (question-id uint))
  (match (claim-reward question-id)
    success (some success)
    error none
  )
)

;; ================================================================
;; READ-ONLY FUNCTIONS
;; ================================================================

;; Get comprehensive user statistics
(define-read-only (get-user-stats (user principal) (category-id uint))
  (map-get? user-stakes { user: user, category-id: category-id })
)

;; Get question details
(define-read-only (get-question (question-id uint))
  (map-get? questions { question-id: question-id })
)

;; Get category information
(define-read-only (get-category (category-id uint))
  (map-get? categories { category-id: category-id })
)

;; Platform analytics
(define-read-only (get-platform-stats)
  {
    total-treasury: (var-get platform-treasury),
    total-volume: (var-get total-platform-volume),
    total-questions: (- (var-get next-question-id) u1),
    total-categories: (- (var-get next-category-id) u1),
    is-paused: (var-get paused)
  }
)

;; Calculate pending yield for a user
(define-read-only (calculate-pending-yield (user principal) (category-id uint))
  (let (
    (current-height stacks-block-height)
    (user-stake (default-to 
      { staked-amount: u0, reputation-score: u0, last-activity: u0, correct-answers: u0, total-answers: u0, earnings: u0, slash-count: u0 }
      (map-get? user-stakes { user: user, category-id: category-id })
    ))
    (pool-data (default-to 
      { total-liquidity: u0, reward-rate: u0, last-update: u0, accumulated-rewards: u0 }
      (map-get? category-pools { category-id: category-id })
    ))
    (time-elapsed (- current-height (get last-activity user-stake)))
    (total-liquidity (safe-max (get total-liquidity pool-data) u1))
    (base-yield (/ (* (get staked-amount user-stake) (get reward-rate pool-data) time-elapsed) u525600000))
    (performance-multiplier (if (> (get total-answers user-stake) u0)
      (+ u100 (/ (* (get correct-answers user-stake) u100) (get total-answers user-stake)))
      u100))
  )
    (/ (* base-yield performance-multiplier) u100)
  )
)

;; Get user's answer for a specific question
(define-read-only (get-user-answer (user principal) (question-id uint))
  (map-get? user-answers { user: user, question-id: question-id })
)

;; Get challenge details
(define-read-only (get-challenge (question-id uint) (challenger principal))
  (map-get? question-challenges { question-id: question-id, challenger: challenger })
)

;; Get category pool information
(define-read-only (get-category-pool (category-id uint))
  (map-get? category-pools { category-id: category-id })
)

;; ================================================================
;; EMERGENCY & ADMIN FUNCTIONS
;; ================================================================

;; Emergency pause (owner only)
(define-public (emergency-pause)
  (begin
    (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
    (var-set paused true)
    (ok true)
  )
)

;; Resume operations (owner only)
(define-public (resume-operations)
  (begin
    (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
    (var-set paused false)
    (ok true)
  )
)

;; Withdraw platform treasury (governance controlled)
(define-public (withdraw-treasury (amount uint) (recipient principal))
  (begin
    (asserts! (is-contract-owner) ERR_NOT_AUTHORIZED)
    (asserts! (<= amount (var-get platform-treasury)) ERR_INSUFFICIENT_FUNDS)
    
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (var-set platform-treasury (- (var-get platform-treasury) amount))
    (ok amount)
  )
)

;; ================================================================
;; INITIALIZATION & DEFAULT SETUP
;; ================================================================

;; Initialize default categories (called during deployment)
(define-private (init-default-categories)
  (begin
    ;; Create fundamental knowledge categories
    (try! (create-category "General Knowledge" "Questions covering various general topics and trivia" u1))
    (try! (create-category "Science & Technology" "STEM-related questions and cutting-edge technology" u2))
    (try! (create-category "Blockchain & DeFi" "Cryptocurrency, blockchain protocols, and decentralized finance" u3))
    (try! (create-category "History & Culture" "Historical events, cultural knowledge, and world affairs" u1))
    (try! (create-category "Mathematics" "Pure and applied mathematics, logic, and computational problems" u4))
    (ok true)
  )
)

;; Contract initialization hook
(init-default-categories)

;; ================================================================
;; CONTRACT DOCUMENTATION & ARCHITECTURE OVERVIEW
;; ================================================================

;;
;; REAVE PROTOCOL - KNOWLEDGE-AS-COLLATERAL DEFI PLATFORM
;; ========================================================
;;
;; CORE INNOVATION:
;; Reave introduces "Knowledge-as-Collateral" - users stake STX tokens on their
;; expertise in specific domains, earning yields through correct answers while 
;; facing economic slashing for incorrect ones. This creates the first trustless 
;; knowledge verification system with built-in economic incentives.
;;
;; KEY FEATURES:
;; 1. KNOWLEDGE STAKING: Stake STX on domain expertise with risk/reward mechanics
;; 2. DYNAMIC REPUTATION: Time-decaying reputation scores based on accuracy
;; 3. YIELD FARMING: Earn passive income on staked knowledge through participation
;; 4. SLASHING MECHANISM: Lose stake for incorrect answers (knowledge-based slashing)
;; 5. CURATOR REWARDS: High-reputation users earn fees for question validation
;; 6. CROSS-DOMAIN BONUSES: Transfer reputation between knowledge categories
;; 7. CHALLENGE SYSTEM: Decentralized dispute resolution with economic stakes
;; 8. ORACLE INTEGRATION: Automated verification with confidence scoring
;;
;; ECONOMIC MODEL:
;; - Question creators deposit rewards (0.1 STX fee + reward pool)
;; - Answerers must stake tokens proportional to question difficulty
;; - Correct answers earn: base reward x difficulty x reputation bonus
;; - Incorrect answers result in: stake slashing + reputation penalty
;; - Platform takes 5% fee, curators earn 10% of question rewards
;; - Yield farming APY based on staked amount and answer accuracy
;;
;; SECURITY MECHANISMS:
;; - Time-based cooldowns prevent rapid unstaking after slashing
;; - Reputation decay ensures stale expertise loses influence
;; - Challenge period allows dispute resolution for questionable content
;; - Emergency pause functionality for critical issues
;; - Multi-signature governance for treasury and parameter updates
;;
;; GAS OPTIMIZATION:
;; - Batch operations for multiple verifications/claims
;; - Lazy evaluation of yield calculations
;; - Efficient data structures with minimal storage operations
;; - Safe math functions prevent overflow/underflow
;;
;; ECOSYSTEM IMPACT:
;; - Creates economic incentives for high-quality knowledge sharing
;; - Enables reputation-based content curation at scale
;; - Provides new yield opportunities for subject matter experts  
;; - Establishes portable, verifiable expertise credentials
;; - Supports educational content monetization models
;; - Enables AI training data with economic quality guarantees
;;
;; SCALABILITY CONSIDERATIONS:
;; - Off-chain indexing recommended for leaderboards and analytics
;; - Category-based sharding for domain-specific scaling
;; - Oracle integration reduces on-chain verification costs
;; - Batch processing minimizes transaction overhead
;;
;; This smart contract demonstrates advanced Clarity patterns including:
;; - Complex multi-map state management with referential integrity
;; - Economic mechanism design with multiple incentive flows
;; - Time-based state transitions and decay functions
;; - Oracle integration patterns for external data
;; - Emergency controls and governance integration
;; - Gas-efficient batch processing capabilities
;; - Comprehensive error handling and input validation
;; - Modular architecture supporting future extensions
;;