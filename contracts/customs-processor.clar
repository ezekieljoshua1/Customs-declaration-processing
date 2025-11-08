;; Customs Processor Contract
;; Manages import/export declarations, duty calculations, document verification, and customs clearance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-declaration-not-found (err u101))
(define-constant err-invalid-amount (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-already-cleared (err u104))
(define-constant err-inspection-required (err u105))
(define-constant err-documents-incomplete (err u106))
(define-constant err-payment-required (err u107))
(define-constant err-invalid-status (err u108))

;; Declaration Types
(define-constant type-import u1)
(define-constant type-export u2)

;; Data Variables
(define-data-var declaration-counter uint u0)
(define-data-var total-declarations uint u0)
(define-data-var total-duties-collected uint u0)
(define-data-var cleared-declarations uint u0)
(define-data-var standard-duty-rate uint u10) ;; 10% standard rate

;; Declaration Records
(define-map declarations
    uint
    {
        declarant: principal,
        declaration-type: uint,
        goods-value: uint,
        calculated-duty: uint,
        duty-paid: bool,
        documents-verified: bool,
        inspection-required: bool,
        inspection-completed: bool,
        status: (string-ascii 20),
        submitted-at: uint,
        cleared-at: (optional uint)
    }
)

;; Document Verification Tracking
(define-map document-records
    uint
    {
        commercial-invoice: bool,
        packing-list: bool,
        bill-of-lading: bool,
        certificate-of-origin: bool,
        other-documents: bool
    }
)

;; Inspection Records
(define-map inspection-results
    uint
    {
        inspector: principal,
        inspection-date: uint,
        passed: bool,
        notes: (string-ascii 200)
    }
)

;; Duty Payments
(define-map duty-payments
    uint
    uint
)

;; Clearance Authorizations
(define-map clearance-records
    uint
    {
        authorized-by: principal,
        authorization-date: uint,
        clearance-code: (string-ascii 50)
    }
)

;; Declaration Management Functions

;; Submit customs declaration
(define-public (submit-declaration (declaration-type uint) (goods-value uint))
    (let
        (
            (new-declaration-id (+ (var-get declaration-counter) u1))
            (calculated-duty (calculate-duty goods-value))
            (requires-inspection (needs-inspection goods-value))
        )
        (asserts! (> goods-value u0) err-invalid-amount)
        (asserts! (or (is-eq declaration-type type-import) (is-eq declaration-type type-export)) err-invalid-status)
        
        (map-set declarations new-declaration-id {
            declarant: tx-sender,
            declaration-type: declaration-type,
            goods-value: goods-value,
            calculated-duty: calculated-duty,
            duty-paid: false,
            documents-verified: false,
            inspection-required: requires-inspection,
            inspection-completed: false,
            status: "submitted",
            submitted-at: stacks-block-height,
            cleared-at: none
        })
        
        ;; Initialize document tracking
        (map-set document-records new-declaration-id {
            commercial-invoice: false,
            packing-list: false,
            bill-of-lading: false,
            certificate-of-origin: false,
            other-documents: false
        })
        
        (var-set declaration-counter new-declaration-id)
        (var-set total-declarations (+ (var-get total-declarations) u1))
        
        (ok new-declaration-id)
    )
)

;; Calculate duty based on goods value
(define-private (calculate-duty (goods-value uint))
    (/ (* goods-value (var-get standard-duty-rate)) u100)
)

;; Determine if inspection is needed
(define-private (needs-inspection (goods-value uint))
    (> goods-value u100000) ;; High-value goods require inspection
)

;; Document Verification Functions

;; Verify documents
(define-public (verify-documents (declaration-id uint) (invoice bool) (packing bool) (lading bool) (origin bool) (other bool))
    (let
        (
            (declaration-data (unwrap! (map-get? declarations declaration-id) err-declaration-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set document-records declaration-id {
            commercial-invoice: invoice,
            packing-list: packing,
            bill-of-lading: lading,
            certificate-of-origin: origin,
            other-documents: other
        })
        
        (let
            (
                (all-verified (and (and (and invoice packing) lading) (and origin other)))
            )
            (map-set declarations declaration-id (merge declaration-data {
                documents-verified: all-verified,
                status: (if all-verified "documents-verified" "documents-pending")
            }))
            (ok all-verified)
        )
    )
)

;; Payment Processing Functions

;; Pay customs duty
(define-public (pay-duty (declaration-id uint) (amount uint))
    (let
        (
            (declaration-data (unwrap! (map-get? declarations declaration-id) err-declaration-not-found))
        )
        (asserts! (is-eq tx-sender (get declarant declaration-data)) err-unauthorized)
        (asserts! (not (get duty-paid declaration-data)) err-invalid-status)
        (asserts! (is-eq amount (get calculated-duty declaration-data)) err-invalid-amount)
        
        (map-set duty-payments declaration-id amount)
        (map-set declarations declaration-id (merge declaration-data {
            duty-paid: true,
            status: "duty-paid"
        }))
        
        (var-set total-duties-collected (+ (var-get total-duties-collected) amount))
        
        (ok true)
    )
)

;; Inspection Functions

;; Record inspection result
(define-public (record-inspection (declaration-id uint) (passed bool) (notes (string-ascii 200)))
    (let
        (
            (declaration-data (unwrap! (map-get? declarations declaration-id) err-declaration-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (get inspection-required declaration-data) err-invalid-status)
        
        (map-set inspection-results declaration-id {
            inspector: tx-sender,
            inspection-date: stacks-block-height,
            passed: passed,
            notes: notes
        })
        
        (map-set declarations declaration-id (merge declaration-data {
            inspection-completed: true,
            status: (if passed "inspection-passed" "inspection-failed")
        }))
        
        (ok passed)
    )
)

;; Clearance Functions

;; Authorize customs clearance
(define-public (authorize-clearance (declaration-id uint) (clearance-code (string-ascii 50)))
    (let
        (
            (declaration-data (unwrap! (map-get? declarations declaration-id) err-declaration-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (get documents-verified declaration-data) err-documents-incomplete)
        (asserts! (get duty-paid declaration-data) err-payment-required)
        
        ;; Check inspection if required
        (if (get inspection-required declaration-data)
            (asserts! (get inspection-completed declaration-data) err-inspection-required)
            true
        )
        
        (asserts! (not (is-eq (get status declaration-data) "cleared")) err-already-cleared)
        
        (map-set clearance-records declaration-id {
            authorized-by: tx-sender,
            authorization-date: stacks-block-height,
            clearance-code: clearance-code
        })
        
        (map-set declarations declaration-id (merge declaration-data {
            status: "cleared",
            cleared-at: (some stacks-block-height)
        }))
        
        (var-set cleared-declarations (+ (var-get cleared-declarations) u1))
        
        (ok true)
    )
)

;; Read-only Functions

;; Get declaration details
(define-read-only (get-declaration (declaration-id uint))
    (map-get? declarations declaration-id)
)

;; Get document verification status
(define-read-only (get-document-status (declaration-id uint))
    (map-get? document-records declaration-id)
)

;; Get inspection results
(define-read-only (get-inspection-result (declaration-id uint))
    (map-get? inspection-results declaration-id)
)

;; Get clearance record
(define-read-only (get-clearance-record (declaration-id uint))
    (map-get? clearance-records declaration-id)
)

;; Get duty payment amount
(define-read-only (get-duty-payment (declaration-id uint))
    (map-get? duty-payments declaration-id)
)

;; Get system statistics
(define-read-only (get-system-stats)
    {
        total-declarations: (var-get total-declarations),
        cleared-declarations: (var-get cleared-declarations),
        total-duties-collected: (var-get total-duties-collected),
        standard-duty-rate: (var-get standard-duty-rate)
    }
)

;; Administrative Functions

;; Update duty rate
(define-public (update-duty-rate (new-rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-rate u100) err-invalid-amount)
        (var-set standard-duty-rate new-rate)
        (ok true)
    )
)

