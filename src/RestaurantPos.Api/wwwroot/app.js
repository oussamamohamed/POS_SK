// Restaurant POS Web Client Interactive Application
document.addEventListener('DOMContentLoaded', async () => {
    await window.i18nReady;
    // App State
    const state = {
        operator: { name: 'Alexandre Dupont (Manager)', role: 'FloorManager', id: null },
        categories: [],
        products: [],
        tables: [],
        printers: [],
        hotelRooms: [],
        gridLayouts: {},
        activeGridPage: 0,
        activeAdminGridCategory: null,
        activeAdminGridPage: 0,
        draggedSlot: null,
        draggedCatalogItem: null,
        activeCategory: null,
        activeTable: 'Comptoir',
        activeCovers: 1,
        activeOrderId: null,
        destination: 'Takeaway',
        terminalId: 'POS_A',
        heldOrders: [],
        supervisorPinInput: '',
        pendingVoidHoldId: null,
        cart: [],
        // Prise de commande à table : siège actif (null = Partagé), suite active, sièges ajoutés par « + Siège ».
        activeSeat: null,
        activeCourse: 'Direct',
        addedSeats: 0,
        pinInput: '',
        splitGuests: 2,
        selectedTipPercent: 0,
        customTipAmount: 0,
        globalDiscount: null,
        happyHour: {
            isActive: false,
            isOverride: false,
            activeScheduleName: null,
            remainingMinutes: 0,
            pricingTable: {}, // productId -> { happyHourPrice, standardPrice, ruleType }
            countdownInterval: null
        },
        token: localStorage.getItem('pos_jwt_token') || null,
        device: loadStoredDevice()
    };
    if (state.device) state.terminalId = state.device.terminalId;

    function loadStoredDevice() {
        try {
            const raw = localStorage.getItem('pos_device');
            return raw ? JSON.parse(raw) : null;
        } catch {
            return null;
        }
    }

    /** Terminal des rapports fiscaux : celui de l'appareil appairé (c'est là que le serveur écrit les reçus), sinon l'ancien poste principal. */
    function fiscalTerminal() {
        return state.device?.terminalId || 'POS_MAIN_TERM';
    }

    function storeDevice(device) {
        state.device = device;
        if (device) state.terminalId = device.terminalId;
        try {
            if (device) localStorage.setItem('pos_device', JSON.stringify(device));
            else localStorage.removeItem('pos_device');
        } catch {
            // Stockage indisponible : l'appairage reste valable jusqu'au rechargement.
        }
    }

    function setHeader(config, name, value) {
        if (config.headers instanceof Headers) config.headers.set(name, value);
        else if (Array.isArray(config.headers)) config.headers.push([name, value]);
        else config.headers[name] = value;
    }

    // Auto attach JWT bearer token to API requests & handle 401
    const originalFetch = window.fetch;
    window.fetch = async (...args) => {
        let [resource, config] = args;
        const target = new URL(resource instanceof Request ? resource.url : String(resource), location.href);
        const token = state.token || localStorage.getItem('pos_jwt_token');
        // Le JWT ne part que vers l'origine de ce serveur.
        if (token && target.origin === location.origin) {
            config = config || {};
            config.headers = config.headers || {};
            if (config.headers instanceof Headers) {
                if (!config.headers.has('Authorization')) {
                    config.headers.set('Authorization', `Bearer ${token}`);
                }
            } else if (Array.isArray(config.headers)) {
                if (!config.headers.some(([k]) => k.toLowerCase() === 'authorization')) {
                    config.headers.push(['Authorization', `Bearer ${token}`]);
                }
            } else {
                if (!config.headers['Authorization'] && !config.headers['authorization']) {
                    config.headers['Authorization'] = `Bearer ${token}`;
                }
            }
        }
        // Le jeton du poste et la langue ne partent que vers l'API de ce serveur, jamais vers un autre domaine.
        if (target.origin === location.origin && target.pathname.startsWith('/api/')) {
            config = config || {};
            config.headers = config.headers || {};
            if (state.device?.token) setHeader(config, 'X-Device-Token', state.device.token);
            setHeader(config, 'Accept-Language', window.i18n.lang);
        }
        const res = await originalFetch(resource, config);
        if (res.status === 401) {
            const body = await res.clone().json().catch(() => ({}));
            if (body.code === 'device_not_paired') {
                // Poste inconnu ou révoqué : on garde la session opérateur, on demande un code.
                storeDevice(null);
                openDevicePairingModal();
                return res;
            }
        }
        // Un 401 d'une requête partie avec un autre jeton (ou sans) ne doit pas effacer le jeton posé depuis.
        const currentToken = state.token || localStorage.getItem('pos_jwt_token');
        if (res.status === 401 && !resource.toString().includes('/api/auth/login') && (currentToken || null) === (token || null)) {
            console.warn('Requête API 401: session non authentifiée ou expirée. Verrouillage du terminal.');
            state.token = null;
            localStorage.removeItem('pos_jwt_token');
            if (elements.pinLockModal) {
                elements.pinLockModal.classList.add('active');
                state.pinInput = '';
                updatePinDots();
            }
        }
        return res;
    };

    // DOM Elements
    const elements = {
        // Nav
        navBtns: document.querySelectorAll('.nav-btn'),
        viewPanels: document.querySelectorAll('.view-panel'),
        btnLockTerminal: document.getElementById('btnLockTerminal'),
        operatorPill: document.getElementById('operatorPill'),
        currentOperatorName: document.getElementById('currentOperatorName'),
        currentOperatorRole: document.getElementById('currentOperatorRole'),

        // Cart
        cartItemsList: document.getElementById('cartItemsList'),
        summaryHt: document.getElementById('summaryHt'),
        summaryVat: document.getElementById('summaryVat'),
        summaryTtc: document.getElementById('summaryTtc'),
        btnClearCart: document.getElementById('btnClearCart'),
        btnSendKitchen: document.getElementById('btnSendKitchen'),
        btnFireSuite: document.getElementById('btnFireSuite'),
        btnDiscountModal: document.getElementById('btnDiscountModal'),
        btnTransferModal: document.getElementById('btnTransferModal'),
        btnSplitBill: document.getElementById('btnSplitBill'),
        btnPayModal: document.getElementById('btnPayModal'),
        posView: document.getElementById('posView'),
        cartPanel: document.getElementById('cartPanel'),
        cartScrim: document.getElementById('cartScrim'),
        btnCartClose: document.getElementById('btnCartClose'),
        btnCartToggle: document.getElementById('btnCartToggle'),
        btnCartBarPay: document.getElementById('btnCartBarPay'),
        btnCartBarKitchen: document.getElementById('btnCartBarKitchen'),
        cartBarCount: document.getElementById('cartBarCount'),
        cartBarTotal: document.getElementById('cartBarTotal'),
        activeTableBadge: document.getElementById('activeTableBadge'),
        activeCoversBadge: document.getElementById('activeCoversBadge'),

        // Feature 018: Takeaway & Direct Sales
        destinationToggleGroup: document.getElementById('destinationToggleGroup'),
        btnDestTakeaway: document.getElementById('btnDestTakeaway'),
        btnDestEatIn: document.getElementById('btnDestEatIn'),
        btnHeldQueue: document.getElementById('btnHeldQueue'),
        heldBadgeCount: document.getElementById('heldBadgeCount'),
        btnHoldCart: document.getElementById('btnHoldCart'),
        cartFastCashBar: document.getElementById('cartFastCashBar'),
        inputPickupBuzzer: document.getElementById('inputPickupBuzzer'),
        selectMealVoucherPolicy: document.getElementById('selectMealVoucherPolicy'),
        chkPrintFiscalReceipt: document.getElementById('chkPrintFiscalReceipt'),
        changeOverlayModal: document.getElementById('changeOverlayModal'),
        changeOverlayAmount: document.getElementById('changeOverlayAmount'),
        changeOverlayDetails: document.getElementById('changeOverlayDetails'),
        changeOverlayPickupNumber: document.getElementById('changeOverlayPickupNumber'),
        changeOverlayBuzzer: document.getElementById('changeOverlayBuzzer'),
        changeOverlayBuzzerVal: document.getElementById('changeOverlayBuzzerVal'),
        changeOverlayCreditVoucherBox: document.getElementById('changeOverlayCreditVoucherBox'),
        changeOverlayCreditVoucherCode: document.getElementById('changeOverlayCreditVoucherCode'),
        changeOverlayCreditVoucherAmount: document.getElementById('changeOverlayCreditVoucherAmount'),
        btnChangeDone: document.getElementById('btnChangeDone'),
        heldOrdersModal: document.getElementById('heldOrdersModal'),
        btnCloseHeldModal: document.getElementById('btnCloseHeldModal'),
        heldOrdersList: document.getElementById('heldOrdersList'),
        supervisorPinModal: document.getElementById('supervisorPinModal'),
        supervisorPinInput: document.getElementById('supervisorPinInput'),
        btnCancelSupervisorPin: document.getElementById('btnCancelSupervisorPin'),
        btnConfirmSupervisorPin: document.getElementById('btnConfirmSupervisorPin'),
        agecPromptModal: document.getElementById('agecPromptModal'),
        btnAgecYes: document.getElementById('btnAgecYes'),
        btnAgecNo: document.getElementById('btnAgecNo'),
        agecCountdown: document.getElementById('agecCountdown'),

        // Happy Hour Elements (Feature 019)
        happyHourBanner: document.getElementById('happyHourBanner'),
        hhBannerTitle: document.getElementById('hhBannerTitle'),
        hhBannerSubtitle: document.getElementById('hhBannerSubtitle'),
        hhCountdownTime: document.getElementById('hhCountdownTime'),
        btnHhOverrideQuickAction: document.getElementById('btnHhOverrideQuickAction'),
        hhOverrideModal: document.getElementById('hhOverrideModal'),
        btnCloseHhOverrideModal: document.getElementById('btnCloseHhOverrideModal'),
        inputHhPin: document.getElementById('inputHhPin'),
        inputHhReason: document.getElementById('inputHhReason'),
        btnHhExtend30: document.getElementById('btnHhExtend30'),
        btnHhForce60: document.getElementById('btnHhForce60'),
        btnHhForceStop: document.getElementById('btnHhForceStop'),

        // Catalog
        quickKeysBar: document.getElementById('quickKeysBar'),
        categoryTabsBar: document.getElementById('categoryTabsBar'),
        productsGrid: document.getElementById('productsGrid'),
        gridPaginationBar: document.getElementById('gridPaginationBar'),
        btnPrevGridPage: document.getElementById('btnPrevGridPage'),
        btnNextGridPage: document.getElementById('btnNextGridPage'),
        gridPageDots: document.getElementById('gridPageDots'),
        gridPageLabel: document.getElementById('gridPageLabel'),

        // Floor Plan
        floorTablesGrid: document.getElementById('floorTablesGrid'),
        btnOpenAddTableModal: document.getElementById('btnOpenAddTableModal'),

        // KDS
        kdsPendingCards: document.getElementById('kdsPendingCards'),
        kdsInPrepCards: document.getElementById('kdsInPrepCards'),
        kdsReadyCards: document.getElementById('kdsReadyCards'),
        countPending: document.getElementById('countPending'),
        countInPrep: document.getElementById('countInPrep'),
        countReady: document.getElementById('countReady'),
        kdsFilterBtns: document.querySelectorAll('.kds-filter-btn'),

        // Admin
        adminTabBtns: document.querySelectorAll('.admin-tab-btn'),
        adminTabPanes: document.querySelectorAll('.admin-tab-pane'),
        formAddCategory: document.getElementById('formAddCategory'),
        formAddProduct: document.getElementById('formAddProduct'),
        formAddStaff: document.getElementById('formAddStaff'),
        formAddPrinter: document.getElementById('formAddPrinter'),
        adminCategoryList: document.getElementById('adminCategoryList'),
        adminProductList: document.getElementById('adminProductList'),
        adminStaffList: document.getElementById('adminStaffList'),
        adminPrinterList: document.getElementById('adminPrinterList'),
        selectProductCat: document.getElementById('selectProductCat'),
        btnExecuteZ: document.getElementById('btnExecuteZ'),
        btnPrintXReport: document.getElementById('btnPrintXReport'),
        btnReprintZ: document.getElementById('btnReprintZ'),
        btnPreviewX: document.getElementById('btnPreviewX'),
        btnVerifyChains: document.getElementById('btnVerifyChains'),
        fiscalVerificationPanel: document.getElementById('fiscalVerificationPanel'),
        fiscalVerificationSummary: document.getElementById('fiscalVerificationSummary'),
        fiscalChainsTableBody: document.getElementById('fiscalChainsTableBody'),
        periodClosureType: document.getElementById('periodClosureType'),
        periodClosureKey: document.getElementById('periodClosureKey'),
        btnExecutePeriodClosure: document.getElementById('btnExecutePeriodClosure'),
        periodClosureAlert: document.getElementById('periodClosureAlert'),
        periodClosuresTableBody: document.getElementById('periodClosuresTableBody'),
        archivesTableBody: document.getElementById('archivesTableBody'),
        archiveVerifyFileInput: document.getElementById('archiveVerifyFileInput'),
        btnVerifyArchive: document.getElementById('btnVerifyArchive'),
        archiveVerifyAlert: document.getElementById('archiveVerifyAlert'),
        slipTitle: document.getElementById('slipTitle'),
        slipItems: document.getElementById('slipItems'),
        slipDuplicateBanner: document.getElementById('slipDuplicateBanner'),
        reprintReceiptInput: document.getElementById('reprintReceiptInput'),
        btnReprintReceipt: document.getElementById('btnReprintReceipt'),
        reprintReceiptResult: document.getElementById('reprintReceiptResult'),
        btnReprintCurrentReceipt: document.getElementById('btnReprintCurrentReceipt'),
        reprintCurrentReceiptNotice: document.getElementById('reprintCurrentReceiptNotice'),
        slipTerminal: document.getElementById('slipTerminal'),
        slipTotalTtc: document.getElementById('slipTotalTtc'),
        slipTotalHt: document.getElementById('slipTotalHt'),
        slipVatBreakdown: document.getElementById('slipVatBreakdown'),
        slipPaymentBreakdown: document.getElementById('slipPaymentBreakdown'),
        slipPerpetual: document.getElementById('slipPerpetual'),
        rowFiscalYear: document.getElementById('rowFiscalYear'),
        slipFiscalYear: document.getElementById('slipFiscalYear'),
        slipCount: document.getElementById('slipCount'),
        slipHash: document.getElementById('slipHash'),
        slipDate: document.getElementById('slipDate'),
        slipTag: document.getElementById('slipTag'),

        // FEC Export
        btnExportFec: document.getElementById('btnExportFec'),
        btnExportSalesCsv: document.getElementById('btnExportSalesCsv'),
        fecStartDate: document.getElementById('fecStartDate'),
        fecEndDate: document.getElementById('fecEndDate'),
        fecSiren: document.getElementById('fecSiren'),
        fecStatusMessage: document.getElementById('fecStatusMessage'),

        // Financial Dashboard
        kpiSalesTtc: document.getElementById('kpiSalesTtc'),
        kpiSalesHt: document.getElementById('kpiSalesHt'),
        kpiAvgCover: document.getElementById('kpiAvgCover'),
        kpiTotalCovers: document.getElementById('kpiTotalCovers'),
        kpiAvgOrder: document.getElementById('kpiAvgOrder'),
        kpiTotalOrders: document.getElementById('kpiTotalOrders'),
        dashServicesList: document.getElementById('dashServicesList'),
        dashPaymentsList: document.getElementById('dashPaymentsList'),
        dashTopProductsList: document.getElementById('dashTopProductsList'),
        dashStaffList: document.getElementById('dashStaffList'),
        btnRefreshDashboard: document.getElementById('btnRefreshDashboard'),
        dashFilterBtns: document.querySelectorAll('.dash-filter-btn'),

        // Admin Grid Editor
        adminCatalogList: document.getElementById('adminCatalogList'),
        adminStaffList: document.getElementById('adminStaffList'),
        adminPrintersList: document.getElementById('adminPrintersList'),
        selectAdminGridCat: document.getElementById('selectAdminGridCat'),
        adminMatrixGrid: document.getElementById('adminMatrixGrid'),
        adminCatalogListForGrid: document.getElementById('adminCatalogListForGrid'),
        adminGridLayoutVersion: document.getElementById('adminGridLayoutVersion'),
        btnResetGridLayout: document.getElementById('btnResetGridLayout'),
        adminGridPageTabs: document.getElementById('adminGridPageTabs'),
        selectGridDimensionsPreset: document.getElementById('selectGridDimensionsPreset'),
        customDimensionsInputs: document.getElementById('customDimensionsInputs'),
        inputGridCols: document.getElementById('inputGridCols'),
        inputGridRows: document.getElementById('inputGridRows'),
        checkApplyAllGridDimensions: document.getElementById('checkApplyAllGridDimensions'),
        btnApplyGridDimensions: document.getElementById('btnApplyGridDimensions'),

        // Modals
        modifiersModal: document.getElementById('modifiersModal'),
        modifiersModalTitle: document.getElementById('modifiersModalTitle'),
        modifiersModalSubtitle: document.getElementById('modifiersModalSubtitle'),
        modifiersGroupsContainer: document.getElementById('modifiersGroupsContainer'),
        inputModifiersComment: document.getElementById('inputModifiersComment'),
        lblModifiersExtraTotal: document.getElementById('lblModifiersExtraTotal'),
        lblModifiersEffectivePrice: document.getElementById('lblModifiersEffectivePrice'),
        btnCloseModifiersModal: document.getElementById('btnCloseModifiersModal'),
        btnCancelModifiers: document.getElementById('btnCancelModifiers'),
        btnConfirmModifiers: document.getElementById('btnConfirmModifiers'),
        pinLockModal: document.getElementById('pinLockModal'),
        paymentModal: document.getElementById('paymentModal'),
        btnClosePayModal: document.getElementById('btnClosePayModal'),
        splitBillModal: document.getElementById('splitBillModal'),
        addTableModal: document.getElementById('addTableModal'),
        transferTableModal: document.getElementById('transferTableModal'),
        discountModal: document.getElementById('discountModal'),
        roomChargeModal: document.getElementById('roomChargeModal'),
        editProductModal: document.getElementById('editProductModal'),
        editCategoryModal: document.getElementById('editCategoryModal'),
        editStaffModal: document.getElementById('editStaffModal'),
        editPrinterModal: document.getElementById('editPrinterModal'),
        editSlotModal: document.getElementById('editSlotModal'),
        btnCloseEditSlotModal: document.getElementById('btnCloseEditSlotModal'),

        // Form elements for Modals
        formAddNewTable: document.getElementById('formAddNewTable'),
        inputNewTableNum: document.getElementById('inputNewTableNum'),
        inputNewTableCap: document.getElementById('inputNewTableCap'),
        formTransferTable: document.getElementById('formTransferTable'),
        transferSourceTable: document.getElementById('transferSourceTable'),
        selectTargetTable: document.getElementById('selectTargetTable'),
        formApplyDiscount: document.getElementById('formApplyDiscount'),
        selectDiscountTarget: document.getElementById('selectDiscountTarget'),
        selectDiscountReason: document.getElementById('selectDiscountReason'),
        inputDiscountCustomReason: document.getElementById('inputDiscountCustomReason'),
        btnResetDiscount: document.getElementById('btnResetDiscount'),
        inputDiscountVal: document.getElementById('inputDiscountVal'),
        selectDiscountUnit: document.getElementById('selectDiscountUnit'),
        groupDiscountType: document.getElementById('groupDiscountType'),
        groupDiscountValue: document.getElementById('groupDiscountValue'),

        // Edit Slot Modal elements
        formEditSlot: document.getElementById('formEditSlot'),
        editSlotRow: document.getElementById('editSlotRow'),
        editSlotCol: document.getElementById('editSlotCol'),
        selectSlotProduct: document.getElementById('selectSlotProduct'),
        inputSlotCustomLabel: document.getElementById('inputSlotCustomLabel'),
        inputSlotCustomColor: document.getElementById('inputSlotCustomColor'),
        btnUnassignSlot: document.getElementById('btnUnassignSlot'),

        // Hotel Room Charge elements
        formRoomCharge: document.getElementById('formRoomCharge'),
        selectHotelRoom: document.getElementById('selectHotelRoom'),
        roomGuestName: document.getElementById('roomGuestName'),
        roomCreditAvailable: document.getElementById('roomCreditAvailable'),
        roomChargeTotalAmount: document.getElementById('roomChargeTotalAmount'),
        signatureCanvas: document.getElementById('signatureCanvas'),
        btnClearSignature: document.getElementById('btnClearSignature'),
        btnOpenRoomChargeModal: document.getElementById('btnOpenRoomChargeModal'),

        // Payment / Tips elements
        payRemainingAmount: document.getElementById('payRemainingAmount'),
        payTotalWithTip: document.getElementById('payTotalWithTip'),
        inputCustomTip: document.getElementById('inputCustomTip'),
        tipCustomInputRow: document.getElementById('tipCustomInputRow'),
        tipPills: document.querySelectorAll('.btn-tip-pill'),

        // Split Bill
        btnSplitMinus: document.getElementById('btnSplitMinus'),
        btnSplitPlus: document.getElementById('btnSplitPlus'),
        splitGuestsCount: document.getElementById('splitGuestsCount'),
        splitPartitionsList: document.getElementById('splitPartitionsList'),
        btnConfirmSplit: document.getElementById('btnConfirmSplit'),

        // PIN
        btnPinClear: document.getElementById('btnPinClear'),
        btnPinDel: document.getElementById('btnPinDel'),
        toastContainer: document.getElementById('toastContainer')
    };

    // ==================== INITIALIZATION ====================
    async function init() {
        setupNavListeners();
        setupPinKeypad();
        const languageSelect = document.getElementById('languageSelect');
        languageSelect.value = window.i18n.lang;
        languageSelect.addEventListener('change', e => window.i18n.setLanguage(e.target.value));
        const handSelect = document.getElementById('handSelect');
        handSelect.value = document.documentElement.dataset.hand === 'left' ? 'left' : 'right';
        handSelect.addEventListener('change', e => {
            document.documentElement.dataset.hand = e.target.value;
            try { localStorage.setItem('pos_hand', e.target.value); } catch { /* stockage indisponible */ }
        });
        const designSelect = document.getElementById('designSelect');
        designSelect.value = document.documentElement.dataset.design === 'classic' ? 'classic' : 'handi';
        designSelect.addEventListener('change', e => {
            const classic = e.target.value === 'classic';
            window.applyDesign(classic);
            try { localStorage.setItem('pos_design', classic ? 'classic' : 'handi'); } catch { /* stockage indisponible */ }
        });
        setupAdminTabs();
        setupStockForm();
        setupRecipeEditor();
        setupDashboardHandlers();
        setupModals();
        setupEditModals();
        setupForms();
        setupSalesGridPaginationListeners();
        setupAdminGridEditorListeners();
        setupSignatureCanvas();
        setupSignalR();

        // Ensure active authentication session
        if (!(await ensureAuthToken())) {
            elements.pinLockModal.classList.add('active');
            state.pinInput = '';
            updatePinDots();
        }
        startPosHub();
        startKitchenHub();

        await loadCatalogData();
        // Sans jeton, ces chargements (protégés) sont faits par validatePin() après le PIN.
        if (state.token && !sessionLoaded) await loadSessionData();

        setupTakeawayListeners();
        setupHappyHourControls();

        // Check Happy Hour status on startup
        await checkHappyHourStatus();
    }

    // ==================== NAVIGATION ====================
    function setupNavListeners() {
        elements.navBtns.forEach(btn => {
            btn.addEventListener('click', () => {
                const targetViewId = btn.getAttribute('data-view');
                switchView(targetViewId);
            });
        });

        elements.btnLockTerminal.addEventListener('click', lockTerminal);

        if (elements.operatorPill) {
            elements.operatorPill.addEventListener('click', lockTerminal);
        }
    }

    function switchView(viewId) {
        setCartDrawer(false);
        elements.navBtns.forEach(btn => {
            btn.classList.toggle('active', btn.getAttribute('data-view') === viewId);
        });
        elements.viewPanels.forEach(panel => {
            panel.classList.toggle('active', panel.id === viewId);
        });

        if (viewId === 'floorPlanView') loadFloorPlanData();
        if (viewId === 'kdsView') loadKdsData();
        if (viewId === 'menuView') loadMenuAnalysis();
        if (viewId === 'takingsView') loadTakings();
        if (viewId === 'cashView') loadCash();
        if (viewId === 'bookingsView') loadBookings();
        if (viewId === 'adminView') loadAdminData();
        if (viewId === 'fiscalView') loadFiscalViewData();
        if (viewId === 'posView') loadActiveTableOrder(state.activeTable || 'Comptoir');
    }

    // ==================== RÉSERVATIONS ====================
    const bkState = { day: null, list: [], tables: [], bound: false, editing: null };
    const bkPad = (n) => String(n).padStart(2, '0');
    const bkDayString = (d) => `${d.getFullYear()}-${bkPad(d.getMonth() + 1)}-${bkPad(d.getDate())}`;
    const bkTime = (iso) => { const d = new Date(iso); return `${bkPad(d.getHours())}:${bkPad(d.getMinutes())}`; };
    const bkDayBounds = (day) => {
        const from = new Date(`${day}T00:00:00`);
        const to = new Date(from); to.setDate(to.getDate() + 1);
        return [from, to];
    };

    function bkRangeUrl(day) {
        const [from, to] = bkDayBounds(day);
        return `/api/reservations?from=${encodeURIComponent(from.toISOString())}&to=${encodeURIComponent(to.toISOString())}`;
    }

    async function bkFetchList(day) {
        const res = await fetch(bkRangeUrl(day));
        if (!res.ok) throw new Error(String(res.status));
        return res.json();
    }

    async function loadBookings() {
        const body = document.getElementById('bkBody');
        if (!body) return;
        bkBindOnce();
        bkState.day = bkState.day || bkDayString(new Date());
        document.getElementById('bkDate').value = bkState.day;
        try {
            await ensureAuthToken();
            const [list, tablesRes] = await Promise.all([bkFetchList(bkState.day), fetch('/api/tables')]);
            bkState.list = list;
            bkState.tables = (await tablesRes.json()).filter(tb => tb.tableNumber !== 'Comptoir').sort((a, b) => String(a.tableNumber).localeCompare(String(b.tableNumber), undefined, { numeric: true }));
            renderBookings();
        } catch (err) {
            console.error('Erreur chargement réservations:', err);
            body.innerHTML = `<p class="bk-empty">${escapeHtml(t('bookings.load_error'))}</p>`;
        }
    }

    function bkBindOnce() {
        if (bkState.bound) return;
        bkState.bound = true;
        const shiftDay = (n) => {
            const d = new Date(`${bkState.day}T00:00:00`); d.setDate(d.getDate() + n);
            bkState.day = bkDayString(d); loadBookings();
        };
        document.getElementById('bkPrevDay').addEventListener('click', () => shiftDay(-1));
        document.getElementById('bkNextDay').addEventListener('click', () => shiftDay(1));
        document.getElementById('bkToday').addEventListener('click', () => { bkState.day = bkDayString(new Date()); loadBookings(); });
        document.getElementById('bkDate').addEventListener('change', (e) => { if (e.target.value) { bkState.day = e.target.value; loadBookings(); } });
        document.getElementById('bkNew').addEventListener('click', () => openBookingModal(null));
        document.getElementById('bkClose').addEventListener('click', () => document.getElementById('bookingModal').classList.remove('active'));
        document.getElementById('bkBody').addEventListener('click', (e) => {
            const el = e.target.closest('[data-bk-id]');
            if (el) openBookingModal(bkState.list.find(r => r.id === el.dataset.bkId));
        });
        document.getElementById('bkForm').addEventListener('submit', (e) => { e.preventDefault(); saveBooking(); });
        document.getElementById('bkActions').addEventListener('click', (e) => {
            const btn = e.target.closest('[data-act]');
            if (btn) bookingAction(btn.dataset.act);
        });
        document.getElementById('bkFormWaitlist').addEventListener('change', (e) => {
            document.getElementById('bkFormTable').disabled = e.target.checked;
            document.getElementById('bkQuoteGroup').hidden = !e.target.checked;
        });
    }

    // ==================== À TRAITER (cloche et pastilles) ====================
    // shortcut: temps cible de cuisine fixé à 12 min (comme la démo Handi) ; à passer en réglage de l'établissement si besoin.
    const KITCHEN_TARGET_MINUTES = 12;
    const NEEDS_VIEW = { bill: 'floorPlanView', kitchen: 'kdsView', booking: 'bookingsView', wait: 'bookingsView', lowStock: 'adminView', alert: 'adminView' };
    const needsState = { items: [] };

    async function fetchJsonOrEmpty(url) {
        try {
            const res = await fetch(url);
            return res.ok ? await res.json() : [];
        } catch {
            return [];
        }
    }

    /** Ce qui attend un humain maintenant : additions demandées, plats en retard, clients attendus en retard, attentes dépassées. */
    async function refreshNeeds() {
        const btn = document.getElementById('needsBtn');
        if (!btn) return;
        if (!(state.token || localStorage.getItem('pos_jwt_token'))) { needsState.items = []; paintNeeds(); return; }
        const now = Date.now();
        const [tables, tickets, today, stockAlerts, openAlerts] = await Promise.all([
            fetchJsonOrEmpty('/api/tables'), fetchJsonOrEmpty('/api/kds/tickets'), fetchJsonOrEmpty(bkRangeUrl(bkDayString(new Date()))), fetchJsonOrEmpty('/api/stock/alerts'), fetchJsonOrEmpty('/api/alerts?state=open')
        ]);
        const items = [];
        tables.filter(tb => tb.status === 2).forEach(tb => items.push({
            kind: 'bill', target: tb.tableNumber, since: now,
            title: t('needs.bill', { table: tb.tableNumber }), sub: t('needs.bill_sub', { covers: tb.coversCount || 0, waiter: tb.assignedWaiterName || '—' })
        }));
        tickets.filter(k => (k.status === 0 || k.status === 1) && now - new Date(k.dispatchedAtUtc).getTime() > KITCHEN_TARGET_MINUTES * 60000).forEach(k => items.push({
            kind: 'kitchen', target: k.tableNumber, since: new Date(k.dispatchedAtUtc).getTime(),
            title: t('needs.late_food', { table: k.tableNumber }), sub: t('needs.late_food_sub', { time: bkTime(k.dispatchedAtUtc), server: k.serverName || '—' })
        }));
        today.filter(r => r.isLate).forEach(r => items.push({
            kind: 'booking', target: r.id, since: new Date(r.startsAtUtc).getTime(),
            title: t('needs.booking_late', { name: r.guestName }), sub: t('needs.booking_sub', { covers: r.covers, time: bkTime(r.startsAtUtc), table: r.tableNumber || '—' })
        }));
        today.filter(r => r.isWaitlist && r.status === 0 && r.quoteMinutes && now - new Date(r.startsAtUtc).getTime() > r.quoteMinutes * 60000).forEach(r => items.push({
            kind: 'wait', target: r.id, since: new Date(r.startsAtUtc).getTime(),
            title: t('needs.waitlist_over', { name: r.guestName }), sub: t('needs.waitlist_sub', { covers: r.covers, quote: r.quoteMinutes })
        }));
        (stockAlerts.lowStock || []).forEach(a => items.push({
            kind: 'lowStock', target: a.ingredientId, since: now,
            title: t('needs.low_stock', { name: a.name }), sub: t('needs.low_stock_sub', { stock: a.stockMilli / 1000, unit: stockUnitKey(a.unit), low: a.lowStockMilli / 1000 })
        }));
        (Array.isArray(openAlerts) ? openAlerts : []).forEach(a => items.push({
            kind: 'alert', target: a.id, since: new Date(a.createdAtUtc).getTime(),
            title: t('alerts.rule_' + a.ruleType), sub: alertSummary(a)
        }));
        needsState.items = items.sort((a, b) => a.since - b.since);
        paintNeeds();
    }

    function paintNeeds() {
        const items = needsState.items;
        const btn = document.getElementById('needsBtn');
        document.getElementById('needsN').textContent = items.length;
        btn.classList.toggle('on', items.length > 0);
        const count = (view) => items.filter(i => NEEDS_VIEW[i.kind] === view).length;
        [['btnNavFloor', 'floorPlanView'], ['btnNavKds', 'kdsView'], ['btnNavBookings', 'bookingsView']].forEach(([id, view]) => {
            const el = document.getElementById(id);
            const n = count(view);
            if (el) { if (n) el.setAttribute('data-badge', String(n)); else el.removeAttribute('data-badge'); }
        });
        const pop = document.getElementById('needsPop');
        if (pop.hidden) return;
        pop.innerHTML = `<p class="needs-pop-h">${escapeHtml(t('needs.title'))}</p>` + (items.length
            ? `<ul class="needs-list">${items.map((i, n) => `<li><button type="button" data-need="${n}"><b>${escapeHtml(i.title)}</b><span>${escapeHtml(i.sub)}</span></button></li>`).join('')}</ul>`
            : `<p class="needs-empty">${escapeHtml(t('needs.empty'))}</p>`);
    }

    /** Ouvre la vue concernée puis met l'élément en évidence. */
    async function focusOn(item) {
        switchView(NEEDS_VIEW[item.kind]);
        if (item.kind === 'lowStock') { document.querySelector('button[data-admin-tab="tabStock"]')?.click(); return; }
        if (item.kind === 'alert') { document.querySelector('button[data-admin-tab="tabAlerts"]')?.click(); return; }
        await new Promise(r => setTimeout(r, 400));
        const sel = item.kind === 'bill' ? `[data-table="${CSS.escape(item.target)}"]` : item.kind === 'kitchen' ? null : `[data-bk-id="${CSS.escape(item.target)}"]`;
        const el = sel && document.querySelector(sel);
        if (!el) return;
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'smooth' });
        el.classList.remove('flash'); void el.offsetWidth; el.classList.add('flash');
    }

    (function bindNeeds() {
        const btn = document.getElementById('needsBtn'), pop = document.getElementById('needsPop');
        if (!btn || !pop) return;
        const close = () => { pop.hidden = true; btn.setAttribute('aria-expanded', 'false'); };
        btn.addEventListener('click', (e) => {
            e.stopPropagation();
            pop.hidden = !pop.hidden;
            btn.setAttribute('aria-expanded', String(!pop.hidden));
            if (!pop.hidden) paintNeeds();
        });
        pop.addEventListener('click', (e) => {
            const b = e.target.closest('[data-need]');
            if (!b) return;
            const item = needsState.items[Number(b.dataset.need)];
            close();
            if (item) focusOn(item);
        });
        document.addEventListener('click', (e) => { if (!pop.hidden && !e.target.closest('#needsPop')) close(); });
    })();
    setInterval(refreshNeeds, 30000);

    function renderBookings() {
        const body = document.getElementById('bkBody');
        const nowMs = Date.now();
        const active = bkState.list.filter(r => !r.isWaitlist && (r.status === 0 || r.status === 1));
        const waiting = bkState.list.filter(r => r.isWaitlist && r.status === 0);
        const late = bkState.list.filter(r => r.isLate).length;
        document.getElementById('bkStats').innerHTML = [
            [active.length, 'bookings.stat_bookings', ''],
            [active.reduce((s, r) => s + r.covers, 0), 'bookings.stat_covers', ''],
            [late, 'bookings.stat_late', late ? ' warn' : ''],
            [waiting.length, 'bookings.stat_waitlist', '']
        ].map(([n, key, cls]) => `<div class="bk-stat${cls}"><b>${n}</b><span>${escapeHtml(t(key))}</span></div>`).join('');

        const timed = bkState.list.filter(r => !r.isWaitlist && r.tableNumber);
        const unplaced = bkState.list.filter(r => !r.isWaitlist && !r.tableNumber && (r.status === 0));
        const startH = Math.min(11, ...timed.map(r => new Date(r.startsAtUtc).getHours()));
        const endH = Math.min(26, Math.max(23, ...timed.map(r => Math.ceil((new Date(r.startsAtUtc).getTime() + r.durationMinutes * 60000 - new Date(`${bkState.day}T00:00:00`).getTime()) / 3600000))));
        const dayStart = new Date(`${bkState.day}T00:00:00`).getTime() + startH * 3600000;
        const spanMs = (endH - startH) * 3600000;
        const hourW = 100 / (endH - startH);
        const pos = (ms) => Math.max(0, Math.min(100, ((ms - dayStart) / spanMs) * 100));

        const hours = Array.from({ length: endH - startH + 1 }, (_, i) => `<span class="bk-tl-hour" style="left:${(i * hourW).toFixed(2)}%">${bkPad((startH + i) % 24)}h</span>`).join('');
        const rows = bkState.tables.map(tb => {
            const blocks = timed.filter(r => r.tableNumber === tb.tableNumber).map(r => {
                const s = new Date(r.startsAtUtc).getTime();
                const left = pos(s), width = Math.max(2, pos(s + r.durationMinutes * 60000) - left);
                const label = `${r.guestName} · ${r.covers}`;
                return `<button type="button" class="bk-block bk-st-${r.status}${r.isLate ? ' late' : ''}" style="left:${left.toFixed(2)}%;width:${width.toFixed(2)}%" data-bk-id="${escapeHtml(r.id)}" title="${escapeHtml(`${bkTime(r.startsAtUtc)} ${label} — ${t('bookings.status_' + r.status)}`)}">${escapeHtml(bkTime(r.startsAtUtc))} ${escapeHtml(label)}</button>`;
            }).join('');
            return `<div class="bk-tl-row"><div class="bk-tl-name">${escapeHtml(tb.tableNumber)}</div><div class="bk-tl-track" style="--hour-w:${hourW}%">${blocks}</div></div>`;
        }).join('');
        const nowLine = bkState.day === bkDayString(new Date()) && nowMs >= dayStart && nowMs <= dayStart + spanMs
            ? `<div class="bk-now" style="left:calc(64px + (100% - 64px) * ${(pos(nowMs) / 100).toFixed(4)})"></div>` : '';

        const item = (r, extra, overdue = false) => `<li><button type="button" class="bk-item${r.isLate || overdue ? ' late' : ''}" data-bk-id="${escapeHtml(r.id)}"><span><strong>${escapeHtml(r.guestName)}</strong> · ${r.covers}<small>${escapeHtml(extra)}</small></span>${r.isLate || overdue ? `<span class="bk-late">${escapeHtml(t('bookings.late'))}</span>` : ''}</button></li>`;
        const waitItems = waiting.map(r => {
            const waited = Math.max(0, Math.round((nowMs - new Date(r.startsAtUtc).getTime()) / 60000));
            return item(r, t('bookings.waited', { minutes: waited }) + (r.quoteMinutes ? ' · ' + t('bookings.quoted', { minutes: r.quoteMinutes }) : ''), r.quoteMinutes && waited > r.quoteMinutes);
        }).join('');
        const unplacedItems = unplaced.map(r => item(r, bkTime(r.startsAtUtc))).join('');
        const empty = !bkState.list.length ? `<p class="bk-empty">${escapeHtml(t('bookings.empty'))}</p>` : '';

        body.innerHTML = `${empty}<div class="bk-grid">
            <div class="bk-card"><h3>${escapeHtml(t('bookings.timeline_title'))}</h3>
                <div class="bk-tl"><div class="bk-tl-inner" style="min-width:${64 + (endH - startH) * 48}px">
                    <div class="bk-tl-hours"><div></div><div class="bk-tl-track">${hours}</div></div>${rows}${nowLine}
                </div></div></div>
            <div>
                <div class="bk-card"><h3>${escapeHtml(t('bookings.waitlist_title'))}</h3>${waitItems ? `<ul class="bk-list">${waitItems}</ul>` : `<p class="bk-empty">${escapeHtml(t('bookings.waitlist_empty'))}</p>`}</div>
                <div class="bk-card" style="margin-top:16px;"><h3>${escapeHtml(t('bookings.unplaced_title'))}</h3>${unplacedItems ? `<ul class="bk-list">${unplacedItems}</ul>` : `<p class="bk-empty">${escapeHtml(t('bookings.none_unplaced'))}</p>`}</div>
            </div></div>`;
    }

    function openBookingModal(r) {
        bkState.editing = r || null;
        const $ = (id) => document.getElementById(id);
        $('bkModalTitle').textContent = t(r ? 'bookings.form_edit_title' : 'bookings.form_new_title');
        $('bkId').value = r ? r.id : '';
        $('bkName').value = r ? r.guestName : '';
        $('bkCovers').value = r ? r.covers : 2;
        const start = r ? new Date(r.startsAtUtc) : new Date(Date.now() + 3600000);
        $('bkFormDate').value = r ? bkDayString(start) : bkState.day;
        $('bkFormTime').value = r ? bkTime(r.startsAtUtc) : `${bkPad(start.getHours())}:${bkPad(Math.ceil(start.getMinutes() / 5) * 5 % 60)}`;
        $('bkFormDuration').value = r ? String(r.durationMinutes) : '90';
        const tableSel = $('bkFormTable');
        tableSel.innerHTML = `<option value="">${escapeHtml(t('bookings.field_table_none'))}</option>` + bkState.tables.map(tb => `<option value="${escapeHtml(tb.tableNumber)}">${escapeHtml(tb.tableNumber)} (${tb.capacity})</option>`).join('');
        tableSel.value = r?.tableNumber || '';
        $('bkFormWaitlist').checked = !!r?.isWaitlist;
        tableSel.disabled = !!r?.isWaitlist;
        $('bkQuoteGroup').hidden = !r?.isWaitlist;
        $('bkFormQuote').value = r?.quoteMinutes || 15;
        $('bkFormPhone').value = r?.phone || '';
        $('bkFormPhone').placeholder = r && r.hasPhone && !r.phone ? t('bookings.field_phone_hidden') : '';
        $('bkFormNote').value = r?.note || '';
        $('bkError').hidden = true;
        const booked = !r || r.status === 0;
        $('bkSave').hidden = !booked;
        $('bkSeat').hidden = !(r && r.status === 0);
        $('bkDone').hidden = !(r && r.status === 1);
        $('bkNoShow').hidden = !(r && r.status === 0);
        $('bkCancel').hidden = !(r && r.status === 0);
        $('bookingModal').classList.add('active');
    }

    function bkShowError(message) {
        const el = document.getElementById('bkError');
        el.textContent = message;
        el.hidden = false;
    }

    function bkReadForm() {
        const $ = (id) => document.getElementById(id);
        const name = $('bkName').value.trim();
        const covers = parseInt($('bkCovers').value, 10);
        if (!name) return { error: t('bookings.err_name') };
        if (!(covers >= 1 && covers <= 30)) return { error: t('bookings.err_covers') };
        if (!$('bkFormDate').value || !$('bkFormTime').value) return { error: t('bookings.err_datetime') };
        const phone = $('bkFormPhone').value.trim();
        if (phone && !/^[+0-9 ().-]{6,20}$/.test(phone)) return { error: t('bookings.err_phone') };
        const waitlist = $('bkFormWaitlist').checked;
        return { body: {
            guestName: name,
            covers,
            startsAtUtc: new Date(`${$('bkFormDate').value}T${$('bkFormTime').value}`).toISOString(),
            durationMinutes: parseInt($('bkFormDuration').value, 10),
            tableNumber: waitlist ? null : ($('bkFormTable').value || null),
            note: $('bkFormNote').value.trim() || null,
            phone: phone || null,
            isWaitlist: waitlist,
            quoteMinutes: waitlist ? parseInt($('bkFormQuote').value, 10) || null : null
        } };
    }

    async function bkSend(url, method, payload) {
        const res = await fetch(url, { method, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload) });
        if (!res.ok) {
            bkShowError(await readApiError(res, t('bookings.save_error')));
            return null;
        }
        return res.json();
    }

    async function saveBooking() {
        const form = bkReadForm();
        if (form.error) { bkShowError(form.error); return; }
        const id = document.getElementById('bkId').value;
        const saved = await bkSend(id ? `/api/reservations/${id}` : '/api/reservations', id ? 'PUT' : 'POST', form.body);
        if (!saved) return;
        document.getElementById('bookingModal').classList.remove('active');
        showToast(t('bookings.saved_toast'), 'success');
        loadBookings();
    }

    async function bookingAction(act) {
        const r = bkState.editing;
        if (!r) return;
        let saved;
        if (act === 'seat') {
            const table = document.getElementById('bkFormTable').value || r.tableNumber || null;
            saved = await bkSend(`/api/reservations/${r.id}/seat`, 'POST', { tableNumber: table, operatorId: state.operator?.id || null, waiterName: state.operator?.name || null });
            if (saved) showToast(t('bookings.seated_toast', { table: saved.tableNumber }), 'success');
        } else {
            const status = { done: 2, noshow: 3, cancel: 4 }[act];
            saved = await bkSend(`/api/reservations/${r.id}/status`, 'POST', { status });
        }
        if (!saved) return;
        document.getElementById('bookingModal').classList.remove('active');
        loadBookings();
    }

    // ==================== ENCAISSEMENTS ====================
    const takingsState = { period: 'today', date: '', compare: 'auto', cumulative: false, asTable: false, report: null, receipts: [], journal: [], bound: false };

    function takingsBounds() {
        const start = new Date(); start.setHours(0, 0, 0, 0);
        const day = (d, n) => { const x = new Date(d); x.setDate(x.getDate() + n); return x; };
        if (takingsState.period === 'yesterday') return [day(start, -1), start];
        if (takingsState.period === '7') return [day(start, -6), day(start, 1)];
        if (takingsState.period === '30') return [day(start, -29), day(start, 1)];
        if (takingsState.period === 'date' && takingsState.date) { const d = new Date(`${takingsState.date}T00:00:00`); return [d, day(d, 1)]; }
        return [start, day(start, 1)];
    }

    async function loadTakings() {
        const body = document.getElementById('takingsBody');
        if (!body) return;
        if (!takingsState.bound) {
            takingsState.bound = true;
            document.getElementById('takingsRefresh').addEventListener('click', loadTakings);
            document.getElementById('takingsPeriod').addEventListener('click', (e) => {
                const b = e.target.closest('button[data-period]');
                if (!b) return;
                takingsState.period = b.dataset.period;
                document.getElementById('takingsDate').value = '';
                takingsState.date = '';
                loadTakings();
            });
            document.getElementById('takingsDate').addEventListener('change', (e) => {
                if (!e.target.value) return;
                takingsState.period = 'date';
                takingsState.date = e.target.value;
                loadTakings();
            });
            document.getElementById('takingsCompare').addEventListener('change', (e) => { takingsState.compare = e.target.value; loadTakings(); });
            body.addEventListener('click', async (e) => {
                if (e.target.closest('[data-takings-table]')) { takingsState.asTable = !takingsState.asTable; renderTakings(); return; }
                if (e.target.closest('[data-takings-cumulative]')) { takingsState.cumulative = !takingsState.cumulative; renderTakings(); return; }
                if (e.target.closest('[data-go-z]')) { switchView('fiscalView'); return; }
                if (e.target.closest('#openDailySummary')) { openDailySummary(); return; }
                const voidBtn = e.target.closest('[data-void]');
                if (voidBtn) { openVoidReceipt(voidBtn.dataset.void, voidBtn.dataset.voidNumber); return; }
                const reprint = e.target.closest('[data-reprint]');
                if (reprint) {
                    const res = await fetch(`/api/checkout/receipts/${encodeURIComponent(reprint.dataset.reprint)}/reprint`, { method: 'POST' });
                    if (res.ok) { const j = await res.json(); showToast(t('takings.reprint_done', { n: j.duplicateNumber }), j.printQueued ? 'success' : 'warning'); } else { showToast(await readApiError(res, t('takings.reprint_error')), 'error'); }
                }
            });
        }
        document.querySelectorAll('#takingsPeriod button').forEach(b => b.classList.toggle('active', b.dataset.period === takingsState.period));
        document.getElementById('takingsCompare').value = takingsState.compare;
        try {
            await ensureAuthToken();
            const [from, to] = takingsBounds();
            const range = `from=${encodeURIComponent(from.toISOString())}&to=${encodeURIComponent(to.toISOString())}`;
            const tz = -new Date().getTimezoneOffset();
            const cmp = takingsState.compare === 'auto' ? '' : `&compare=${takingsState.compare}`;
            const [res, receipts, journal] = await Promise.all([
                fetch(`/api/dashboard/takings?${range}&tzOffsetMinutes=${tz}${cmp}`),
                fetchJsonOrEmpty(`/api/dashboard/receipts?${range}`),
                fetchJsonOrEmpty(`/api/dashboard/journal?tzOffsetMinutes=${tz}`)
            ]);
            if (res.status === 403) { body.innerHTML = `<p class="menu-empty">${escapeHtml(t('menu.forbidden'))}</p>`; return; }
            if (!res.ok) throw new Error(String(res.status));
            takingsState.report = await res.json();
            takingsState.receipts = Array.isArray(receipts) ? receipts : [];
            takingsState.journal = Array.isArray(journal) ? journal : [];
            renderTakings();
            loadInsights();
        } catch (err) {
            console.error('Erreur encaissements:', err);
            body.innerHTML = `<p class="menu-empty">${escapeHtml(t('takings.load_error'))}</p>`;
        }
    }

    const takingsEur = (v) => `<bdi dir="ltr">${Number(v).toFixed(2)} €</bdi>`;

    function renderTakings() {
        const r = takingsState.report;
        const body = document.getElementById('takingsBody');
        if (!r || !body) return;
        const eur = takingsEur;
        const pct = r.compareByNowTtc > 0 ? Math.round((r.totalTtc / r.compareByNowTtc - 1) * 100) : null;
        const cmpLabel = t(r.compare === 'previous' ? 'takings.vs_previous' : 'takings.vs_last_week', { pct: pct == null ? '' : `${pct >= 0 ? '+' : '−'}${Math.abs(pct)}` });
        const delta = pct == null ? t('takings.no_comparison') : cmpLabel;
        const tile = (label, value, sub, cls = '') => `<div class="floor-stat${cls}"><b>${value}</b><span>${escapeHtml(label)}</span><small>${sub}</small></div>`;
        const tiles = tile(t('takings.tile_total'), eur(r.totalTtc), escapeHtml(delta), pct != null && pct < 0 ? ' warn' : '') +
            tile(t('takings.tile_covers'), r.covers, '') + tile(t('takings.tile_spend'), eur(r.spendPerCover), escapeHtml(t('takings.before_tips'))) +
            tile(t('takings.tile_tables'), r.tablesTurned, '');
        const extra = tile(t('takings.tile_tips'), eur(r.tipsTotalTtc), '') + tile(t('takings.tile_discounts'), eur(r.discountsTtc), '') +
            tile(t('takings.tile_comps'), eur(r.compsTtc), '') + tile(t('takings.tile_voids'), `${r.voidsCount}`, r.voidsCount ? eur(r.voidsTtc) : '', r.voidsCount ? ' warn' : '');

        const pays = r.paymentMethods || [];
        const maxPay = Math.max(1, ...pays.map(p => p.totalAmount));
        const payHtml = pays.length ? pays.map(p => `<div class="tk-pay"><div class="tk-pay-l"><span>${escapeHtml(p.methodName)}</span><span>${eur(p.totalAmount)} <small>${Math.round(p.percentageOfTotal)} %</small></span></div><div class="tk-pay-t"><i style="width:${(p.totalAmount / maxPay * 100).toFixed(0)}%"></i></div></div>`).join('')
            : `<p class="needs-empty">${escapeHtml(t('takings.none'))}</p>`;
        const none = `<p class="needs-empty">${escapeHtml(t('takings.none'))}</p>`;
        const tipsOf = Object.fromEntries((r.tipsByServer || []).map(x => [x.serverName, x.tipsTtc]));
        const staff = (r.staffPerformance || []).length
            ? `<div class="menu-table-wrap"><table class="menu-table"><thead><tr><th>${escapeHtml(t('takings.col_server'))}</th><th class="num">${escapeHtml(t('takings.col_tables'))}</th><th class="num">${escapeHtml(t('takings.col_takings'))}</th><th class="num">${escapeHtml(t('takings.col_avg'))}</th><th class="num">${escapeHtml(t('takings.col_tips'))}</th></tr></thead><tbody>${r.staffPerformance.map(s => `<tr><td><strong>${escapeHtml(s.serverName)}</strong></td><td class="num">${s.tablesServedCount}</td><td class="num">${eur(s.totalSalesTtc)}</td><td class="num">${eur(s.averageTableTtc)}</td><td class="num">${eur(tipsOf[s.serverName] || 0)}</td></tr>`).join('')}</tbody></table></div>`
            : none;
        const maxCat = Math.max(1, ...(r.categories || []).map(c => c.salesTtc));
        const cats = (r.categories || []).length ? r.categories.map(c => `<div class="tk-pay"><div class="tk-pay-l"><span>${escapeHtml(c.name)} <small>×${c.quantity}</small></span><span>${eur(c.salesTtc)} <small>${Math.round(c.share * 100)} %</small></span></div><div class="tk-pay-t"><i style="width:${(c.salesTtc / maxCat * 100).toFixed(0)}%"></i></div></div>`).join('') : none;
        const top = (r.topProducts || []).length ? `<div class="menu-table-wrap"><table class="menu-table"><tbody>${r.topProducts.map(p => `<tr><td><strong>${escapeHtml(p.productName)}</strong></td><td class="num">×${p.quantitySold}</td><td class="num">${eur(p.totalSalesTtc)}</td></tr>`).join('')}</tbody></table></div>` : none;
        const vat = (r.vat || []).length ? `<div class="menu-table-wrap"><table class="menu-table"><thead><tr><th>${escapeHtml(t('takings.vat_rate'))}</th><th class="num">${escapeHtml(t('takings.vat_base'))}</th><th class="num">${escapeHtml(t('takings.vat_amount'))}</th></tr></thead><tbody>${r.vat.map(v => `<tr><td>${Number(v.ratePercent)} %</td><td class="num">${eur(v.baseHt)}</td><td class="num">${eur(v.vat)}</td></tr>`).join('')}</tbody></table></div>` : none;

        const tickets = takingsState.receipts.length ? `<div class="menu-table-wrap"><table class="menu-table"><thead><tr><th>${escapeHtml(t('takings.col_time'))}</th><th>${escapeHtml(t('takings.col_receipt'))}</th><th>${escapeHtml(t('takings.col_table'))}</th><th>${escapeHtml(t('takings.col_server'))}</th><th>${escapeHtml(t('takings.col_method'))}</th><th class="num">${escapeHtml(t('takings.col_total'))}</th><th></th></tr></thead><tbody>${takingsState.receipts.map(x => {
            const d = new Date(x.atUtc);
            const when = r.granularity === 'day' ? `${bkPad(d.getDate())}/${bkPad(d.getMonth() + 1)} ${bkTime(x.atUtc)}` : bkTime(x.atUtc);
            const flag = x.isCredit ? ` <span class="menu-badge menu-cls-Dog">${escapeHtml(t('takings.credit'))}</span>` : x.isCancelled ? ` <span class="menu-badge menu-badge-missing">${escapeHtml(t('takings.cancelled'))}</span>` : '';
            return `<tr><td>${escapeHtml(when)}</td><td>${escapeHtml(x.receiptNumber)}${flag}</td><td>${escapeHtml(x.tableNumber || '—')}</td><td>${escapeHtml(x.serverName)}</td><td>${escapeHtml((x.methods || []).join(', '))}</td><td class="num">${eur(x.totalTtc)}</td><td>${x.isCredit ? '' : `<button type="button" class="bk-act" data-reprint="${escapeHtml(x.id)}">${escapeHtml(t('takings.reprint'))}</button>`}${x.isCredit || x.isCancelled ? '' : ` <button type="button" class="bk-act" data-void="${escapeHtml(x.id)}" data-void-number="${escapeHtml(x.receiptNumber)}">${escapeHtml(t('takings.void'))}</button>`}</td></tr>`;
        }).join('')}</tbody></table></div>` : none;

        const journal = takingsState.journal.length ? `<ul class="tk-journal">${takingsState.journal.map(e => `<li><time>${escapeHtml(bkTime(e.atUtc))}</time><b>${escapeHtml(journalLabel(e.eventType))}</b><span>${escapeHtml(journalSummary(e))}</span></li>`).join('')}</ul>` : none;

        body.innerHTML = `<div id="insightsBox"></div><div style="margin:8px 0;"><button type="button" class="bk-act" id="openDailySummary">${escapeHtml(t('summary.open'))}</button></div><div class="floor-stats">${tiles}</div><div class="floor-stats">${extra}</div>
            <div class="bk-grid">
                <div class="bk-card"><div class="takings-h"><h3>${escapeHtml(t(r.granularity === 'day' ? 'takings.daily_title' : 'takings.hourly_title'))}</h3><span><button type="button" class="bk-act" data-takings-cumulative aria-pressed="${takingsState.cumulative}">${escapeHtml(t('takings.cumulative'))}</button> <button type="button" class="bk-act" data-takings-table>${escapeHtml(t(takingsState.asTable ? 'takings.as_chart' : 'takings.as_table'))}</button></span></div>${renderTakingsSeries(r, eur)}</div>
                <div><div class="bk-card"><h3>${escapeHtml(t('takings.pay_title'))}</h3>${payHtml}</div>
                <div class="bk-card" style="margin-top:16px;"><h3>${escapeHtml(t('takings.z_title'))}</h3><p class="needs-empty">${escapeHtml(t('takings.z_hint'))}</p><button type="button" class="bk-act" data-go-z>${escapeHtml(t('takings.z_open'))}</button></div></div>
            </div>
            <div class="bk-grid" style="margin-top:16px;">
                <div class="bk-card"><h3>${escapeHtml(t('takings.categories_title'))}</h3>${cats}</div>
                <div><div class="bk-card"><h3>${escapeHtml(t('takings.top_title'))}</h3>${top}</div><div class="bk-card" style="margin-top:16px;"><h3>${escapeHtml(t('takings.vat_title'))}</h3>${vat}</div></div>
            </div>
            <div class="bk-card" style="margin-top:16px;"><h3>${escapeHtml(t('takings.servers_title'))}</h3>${staff}</div>
            <div class="bk-card" style="margin-top:16px;"><h3>${escapeHtml(t('takings.tickets_title'))}</h3>${tickets}</div>
            <div class="bk-card" style="margin-top:16px;"><h3>${escapeHtml(t('takings.journal_title'))}</h3><p class="needs-empty">${escapeHtml(t('takings.journal_hint'))}</p>${journal}</div>`;
        bindTakingsChart();
    }

    /** Libellé d'un événement du journal technique (le type brut sinon). */
    function journalLabel(type) {
        const key = `journal.${type}`;
        const label = t(key);
        return label === key ? type : label;
    }

    // Champs du JET traduits ; l'opérateur et le poste sont déjà dits en tête, le reste garde son nom brut.
    const JOURNAL_FIELDS = new Set(['receiptNumber', 'duplicateNumber', 'documentType', 'role', 'clientIp', 'reason', 'voidedBy', 'error', 'machineName']);
    const JOURNAL_DOCS = new Set(['receipt', 'closure', 'print_job']);
    function journalSummary(entry) {
        const parts = [];
        if (entry.operatorName) parts.push(entry.operatorName);
        if (entry.terminalId) parts.push(entry.terminalId);
        try {
            for (const [key, v] of Object.entries(JSON.parse(entry.payloadJson))) {
                if (parts.length >= 5) break;
                const k = key.charAt(0).toLowerCase() + key.slice(1);
                if (v === null || typeof v === 'object' || k === 'operatorName' || k === 'operatorId' || k === 'terminalId') continue;
                const value = k === 'documentType' && JOURNAL_DOCS.has(v) ? t(`journal.doc.${v}`) : v;
                parts.push(`${JOURNAL_FIELDS.has(k) ? t(`journal.field.${k}`) : k} : ${value}`);
            }
        } catch {
            // Charge utile non JSON : seulement l'opérateur et le poste.
        }
        return parts.join(' · ');
    }

    function renderTakingsSeries(r, eur) {
        let series = r.series;
        if (takingsState.cumulative) {
            let a = 0, b = 0;
            series = series.map(p => { a += p.current; b += p.compare; return { ...p, current: a, compare: b }; });
        }
        const used = series.map((p, i) => (p.current > 0 || p.compare > 0) ? i : -1).filter(i => i >= 0);
        const hourly = r.granularity === 'hour';
        const lo = hourly ? Math.min(11, ...(used.length ? used : [11])) : 0, hi = hourly ? Math.max(22, ...(used.length ? used : [22])) : series.length - 1;
        const pts = series.slice(lo, hi + 1);
        const labelOf = (p) => hourly ? `${String(p.label).padStart(2, '0')}h` : p.label;
        if (takingsState.asTable) {
            return `<table class="menu-table"><thead><tr><th>${escapeHtml(t(hourly ? 'takings.col_hour' : 'takings.col_day'))}</th><th class="num">${escapeHtml(t('takings.current'))}</th><th class="num">${escapeHtml(t('takings.compare'))}</th></tr></thead><tbody>${pts.map(p => `<tr><td>${escapeHtml(labelOf(p))}</td><td class="num">${eur(p.current)}</td><td class="num">${eur(p.compare)}</td></tr>`).join('')}</tbody></table>`;
        }
        const W = 640, H = 290, m = { l: 48, r: 12, t: 14, b: 30 };
        const max = Math.max(1, ...pts.map(p => Math.max(p.current, p.compare))) * 1.08, step = niceStep(max / 4), yMax = Math.ceil(max / step) * step;
        const band = (W - m.l - m.r) / pts.length, bw = Math.min(26, band * .55);
        const cx = i => m.l + band * (i + .5), Y = v => H - m.b - v / yMax * (H - m.t - m.b);
        let grid = '';
        for (let v = 0; v <= yMax + 1e-9; v += step) grid += `<line x1="${m.l}" x2="${W - m.r}" y1="${Y(v).toFixed(1)}" y2="${Y(v).toFixed(1)}" class="menu-grid"/><text x="${m.l - 6}" y="${(Y(v) + 4).toFixed(1)}" text-anchor="end" class="menu-axis">${Math.round(v)}</text>`;
        const every = Math.ceil(pts.length / 14);
        const labels = pts.map((p, i) => i % every === 0 ? `<text x="${cx(i).toFixed(1)}" y="${H - 8}" text-anchor="middle" class="menu-axis">${escapeHtml(hourly ? p.label : p.label.slice(3) + '/' + p.label.slice(0, 2))}</text>` : '').join('');
        const bars = takingsState.cumulative ? '' : pts.map((p, i) => p.current > 0 ? `<rect class="tk-bar" x="${(cx(i) - bw / 2).toFixed(1)}" y="${Y(p.current).toFixed(1)}" width="${bw}" height="${(H - m.b - Y(p.current)).toFixed(1)}" rx="3"/>` : '').join('');
        const path = (key, cls) => `<path class="${cls}" d="M${pts.map((p, i) => `${cx(i).toFixed(1)},${Y(p[key]).toFixed(1)}`).join('L')}"/>`;
        const compareLine = path('compare', 'tk-line');
        const currentLine = takingsState.cumulative ? path('current', 'tk-line tk-cur') : '';
        return `<svg viewBox="0 0 ${W} ${H}" class="menu-chart" role="img" aria-label="${escapeHtml(t('takings.chart_label'))}" data-pts='${escapeHtml(JSON.stringify(pts.map(p => ({ l: labelOf(p), c: p.current, r: p.compare }))))}' data-geo="${m.l},${band.toFixed(2)}">${grid}${labels}${bars}${compareLine}${currentLine}<rect x="${m.l}" y="${m.t}" width="${W - m.l - m.r}" height="${H - m.t - m.b}" fill="transparent" data-hit/></svg>
            <div class="tk-key"><span><i class="bar"></i>${escapeHtml(t('takings.current'))}</span><span><i class="ln"></i>${escapeHtml(t('takings.compare'))}</span></div>`;
    }

    function bindTakingsChart() {
        const svg = document.querySelector('#takingsBody svg[data-pts]');
        if (!svg) return;
        const pts = JSON.parse(svg.dataset.pts), [left, band] = svg.dataset.geo.split(',').map(Number);
        const tip = document.getElementById('takingsTip');
        const show = (e) => {
            const box = svg.getBoundingClientRect(), scale = box.width / 640;
            const i = Math.min(pts.length - 1, Math.max(0, Math.floor(((e.clientX - box.left) / scale - left) / band)));
            const p = pts[i];
            tip.innerHTML = `<b>${escapeHtml(p.l)}</b><span>${escapeHtml(t('takings.current'))} ${Number(p.c).toFixed(2)} €</span><span>${escapeHtml(t('takings.compare'))} ${Number(p.r).toFixed(2)} €</span>`;
            tip.hidden = false;
            tip.style.left = `${Math.min(e.clientX + 16, innerWidth - tip.offsetWidth - 8)}px`;
            tip.style.top = `${Math.max(8, e.clientY - tip.offsetHeight - 12)}px`;
        };
        svg.addEventListener('pointermove', show);
        svg.addEventListener('pointerdown', show);
        svg.addEventListener('pointerleave', () => { tip.hidden = true; });
    }

    // ==================== ANALYSE DU MENU ====================
    const menuState = { days: 7, filter: null, category: '', report: null, bound: false, sortKey: 'quantity', sortDir: -1, pick: null, hot: null };
    const MENU_CLASS_ORDER = ['Star', 'Plowhorse', 'Puzzle', 'Dog'];
    const MENU_EUR = (n) => `<bdi dir="ltr">${Number(n).toFixed(2)} €</bdi>`;

    async function loadMenuAnalysis() {
        const root = document.getElementById('menuView');
        const body = document.getElementById('menuAnalysisBody');
        if (!root || !body) return;
        if (!menuState.bound) {
            menuState.bound = true;
            root.querySelector('.menu-range').addEventListener('click', (e) => {
                const btn = e.target.closest('button[data-days]');
                if (!btn) return;
                menuState.days = Number(btn.dataset.days);
                loadMenuAnalysis();
            });
            body.addEventListener('submit', (e) => {
                const form = e.target.closest('.menu-cost-form');
                if (!form) return;
                e.preventDefault();
                saveMenuCost(form.dataset.cost, form.elements.cost.value);
            });
            body.addEventListener('click', (e) => {
                if (e.target.closest('.menu-cost-form')) return;
                const card = e.target.closest('[data-menu-class]');
                if (card) {
                    menuState.filter = menuState.filter === card.dataset.menuClass ? null : card.dataset.menuClass;
                    renderMenuAnalysis();
                    return;
                }
                const th = e.target.closest('th[data-sort]');
                if (th) {
                    const key = th.dataset.sort;
                    menuState.sortDir = menuState.sortKey === key ? -menuState.sortDir : (key === 'name' ? 1 : -1);
                    menuState.sortKey = key;
                    renderMenuAnalysis();
                    return;
                }
                const dish = e.target.closest('[data-dish]');
                if (dish) {
                    menuState.pick = menuState.pick === dish.dataset.dish ? null : dish.dataset.dish;
                    renderMenuAnalysis();
                }
            });
            body.addEventListener('pointerover', (e) => {
                const dish = e.target.closest('[data-dish]');
                menuFocus(dish ? dish.dataset.dish : null, e.clientX, e.clientY);
            });
            body.addEventListener('pointerleave', () => menuFocus(null));
            document.getElementById('menuCats').addEventListener('click', (e) => {
                const chip = e.target.closest('button[data-cat]');
                if (!chip) return;
                menuState.category = chip.dataset.cat;
                menuState.pick = null;
                loadMenuAnalysis();
            });
        }
        root.querySelectorAll('.menu-range button').forEach(b => b.classList.toggle('active', Number(b.dataset.days) === menuState.days));
        try {
            await ensureAuthToken();
            const to = new Date();
            const from = new Date(to);
            if (menuState.days === 1) from.setHours(0, 0, 0, 0);
            else from.setDate(from.getDate() - menuState.days);
            renderMenuCategories();
            const cat = menuState.category ? `&categoryId=${encodeURIComponent(menuState.category)}` : '';
            const res = await fetch(`/api/menu-analysis?from=${encodeURIComponent(from.toISOString())}&to=${encodeURIComponent(to.toISOString())}${cat}`);
            if (res.status === 403) {
                body.innerHTML = `<p class="menu-empty">${escapeHtml(t('menu.forbidden'))}</p>`;
                return;
            }
            if (!res.ok) throw new Error(String(res.status));
            menuState.report = await res.json();
            // L'énumération MenuClass est sérialisée en nombre (Star = 0 … Dog = 3), comme les autres énumérations de l'API.
            menuState.report.items.forEach(i => { i.cls = i.class == null ? null : MENU_CLASS_ORDER[i.class]; });
            renderMenuAnalysis();
        } catch (err) {
            console.error('Erreur analyse du menu:', err);
            body.innerHTML = `<p class="menu-empty">${escapeHtml(t('menu.load_error'))}</p>`;
        }
    }

    function renderMenuCategories() {
        const box = document.getElementById('menuCats');
        const chips = [['', t('menu.cat_all')]].concat((state.categories || []).map(c => [c.id, c.name]));
        box.innerHTML = chips.map(([id, name]) => `<button type="button" data-cat="${escapeHtml(id)}" aria-pressed="${menuState.category === id}">${escapeHtml(name)}</button>`).join('');
    }

    /** Survol d'un point ou d'une ligne : surligne l'autre et affiche l'infobulle. */
    function menuFocus(id, x, y) {
        menuState.hot = id;
        const body = document.getElementById('menuAnalysisBody');
        const show = id || menuState.pick;
        body.classList.toggle('menu-focus', !!show);
        body.querySelectorAll('[data-dish]').forEach(el => el.classList.toggle('on', el.dataset.dish === show));
        const tip = document.getElementById('menuTip');
        const item = id && menuState.report?.items.find(i => i.productId === id);
        if (!item) { tip.hidden = true; return; }
        tip.innerHTML = `<b>${escapeHtml(item.name)}</b><span>${escapeHtml(t('menu.col_qty'))} ${item.quantity}</span><span>${escapeHtml(t('menu.col_margin'))} ${item.unitMarginHt == null ? '—' : item.unitMarginHt.toFixed(2) + ' €'}</span><span>${escapeHtml(item.cls ? t('menu.class_' + item.cls) : t('menu.missing_cost'))}</span>`;
        tip.hidden = false;
        tip.style.left = `${Math.min(x + 16, innerWidth - tip.offsetWidth - 8)}px`;
        tip.style.top = `${Math.max(8, y - tip.offsetHeight - 12)}px`;
    }

    /** Saisie directe du coût de revient HT d'un plat qui n'en a pas. */
    function menuCostForm(productId) {
        return `<form class="menu-cost-form" data-cost="${escapeHtml(productId)}">
            <input name="cost" type="number" inputmode="decimal" step="0.01" min="0.01" placeholder="${escapeHtml(t('menu.cost_placeholder'))}" aria-label="${escapeHtml(t('menu.cost_placeholder'))}" required>
            <button type="submit" aria-label="${escapeHtml(t('menu.cost_save'))}" title="${escapeHtml(t('menu.cost_save'))}">✓</button>
        </form>`;
    }

    /** Renseigne le coût d'un plat (le reste de l'article est conservé), puis recalcule l'analyse. */
    async function saveMenuCost(productId, raw) {
        const cost = parseFloat(String(raw).replace(',', '.'));
        if (!(cost > 0)) { showToast(t('menu.cost_invalid'), 'warning'); return; }
        document.activeElement?.blur(); // rend le clavier avant que le formulaire ne soit remplacé
        try {
            const list = await (await fetch('/api/catalog/products')).json();
            const p = list.find(x => x.id === productId);
            if (!p) throw new Error('unknown product');
            const res = await fetch(`/api/catalog/products/${productId}`, {
                method: 'PUT',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    name: p.name, categoryId: p.categoryId, price: p.price, cost, taxRatePercent: p.taxRatePercent,
                    description: p.description || '', colorHex: p.colorHex || null, displayOrder: p.displayOrder || 0,
                    isAvailable: p.isAvailable ?? true, isActive: true, isQuickKey: !!p.isQuickKey, stationId: p.preparationStationId || null
                })
            });
            if (!res.ok) { showToast(await readApiError(res, t('admin.product_edit_error')), 'error'); return; }
            showToast(t('menu.cost_saved'), 'success');
            state.gridLayouts = {};
            await loadCatalogData();
            await loadMenuAnalysis();
        } catch (err) {
            console.error('Erreur enregistrement du coût:', err);
            showToast(t('admin.product_edit_error'), 'error');
        }
    }

    function renderMenuAnalysis() {
        const body = document.getElementById('menuAnalysisBody');
        const report = menuState.report;
        if (!body || !report) return;
        if (!report.items.length) {
            body.innerHTML = `<p class="menu-empty">${escapeHtml(t('menu.no_sales'))}</p>`;
            return;
        }
        const counts = Object.fromEntries(MENU_CLASS_ORDER.map(c => [c, report.items.filter(i => i.cls === c).length]));
        const cards = MENU_CLASS_ORDER.map(c => `
            <button type="button" class="menu-card menu-cls-${c}${menuState.filter === c ? ' active' : ''}" data-menu-class="${c}" aria-pressed="${menuState.filter === c}">
                <span class="menu-card-n">${counts[c]}</span>
                <span class="menu-card-t">${escapeHtml(t('menu.class_' + c))}</span>
                <span class="menu-card-h">${escapeHtml(t('menu.hint_' + c))}</span>
            </button>`).join('');
        const missing = report.missingCostCount > 0
            ? `<p class="menu-warn">${escapeHtml(t('menu.missing_cost_banner', { count: report.missingCostCount }))}</p>` : '';
        const sortValue = (i) => ({ name: i.name, quantity: i.quantity, share: i.share, revenueHt: i.revenueHt, unitCost: i.unitCost ?? -1, unitMarginHt: i.unitMarginHt ?? -Infinity, cls: i.class ?? 9 }[menuState.sortKey]);
        const shown = report.items.filter(i => !menuState.filter || i.cls === menuState.filter).sort((a, b) => {
            const x = sortValue(a), y = sortValue(b);
            return (typeof x === 'string' ? x.localeCompare(y) : x - y) * menuState.sortDir;
        });
        const rows = shown.map(i => {
            const cls = i.cls
                ? `<span class="menu-badge menu-cls-${i.cls}">${escapeHtml(t('menu.class_' + i.cls))}</span>`
                : `<span class="menu-badge menu-badge-missing">${escapeHtml(t('menu.missing_cost'))}</span>`;
            return `<tr data-dish="${escapeHtml(i.productId)}" class="${menuState.pick === i.productId ? 'picked' : ''}">
                <td><strong>${escapeHtml(i.name)}</strong>${i.categoryName ? `<small>${escapeHtml(i.categoryName)}</small>` : ''}</td>
                <td class="num">${i.quantity}</td>
                <td class="num"><bdi dir="ltr">${(i.share * 100).toFixed(1)} %</bdi></td>
                <td class="num">${MENU_EUR(i.revenueHt)}</td>
                <td class="num">${i.unitCost == null ? menuCostForm(i.productId) : MENU_EUR(i.unitCost)}</td>
                <td class="num">${i.unitMarginHt == null ? '—' : MENU_EUR(i.unitMarginHt)}</td>
                <td>${cls}</td>
            </tr>`;
        }).join('');
        body.innerHTML = `
            ${missing}
            <div class="menu-cards">${cards}</div>
            <div class="menu-chart-wrap">${renderMenuScatter(report)}</div>
            ${renderMenuPick(report)}
            <div class="menu-table-wrap"><table class="menu-table">
                <thead><tr>${[['name', 'menu.col_dish', ''], ['quantity', 'menu.col_qty', 'num'], ['share', 'menu.col_share', 'num'], ['revenueHt', 'menu.col_revenue', 'num'], ['unitCost', 'menu.col_cost', 'num'], ['unitMarginHt', 'menu.col_margin', 'num'], ['cls', 'menu.col_class', '']]
                    .map(([key, label, cls]) => `<th data-sort="${key}" class="${cls}" aria-sort="${menuState.sortKey === key ? (menuState.sortDir > 0 ? 'ascending' : 'descending') : 'none'}" tabindex="0">${escapeHtml(t(label))}</th>`).join('')}</tr></thead>
                <tbody>${rows}</tbody>
            </table></div>`;
    }

    /** Fiche du plat choisi (point ou ligne touchés). */
    function renderMenuPick(report) {
        const i = report.items.find(x => x.productId === menuState.pick);
        if (!i) return '';
        const euros = (v) => v == null ? '—' : `<bdi dir="ltr">${Number(v).toFixed(2)} €</bdi>`;
        const klass = i.cls ? `<span class="menu-badge menu-cls-${i.cls}">${escapeHtml(t('menu.class_' + i.cls))}</span> ${escapeHtml(t('menu.hint_' + i.cls))}` : escapeHtml(t('menu.missing_cost'));
        return `<div class="menu-pick"><b>${escapeHtml(i.name)}</b><dl>
            <div><dt>${escapeHtml(t('menu.col_qty'))}</dt><dd>${i.quantity}</dd></div>
            <div><dt>${escapeHtml(t('menu.col_revenue'))}</dt><dd>${euros(i.revenueHt)}</dd></div>
            <div><dt>${escapeHtml(t('menu.col_cost'))}</dt><dd>${i.unitCost == null ? menuCostForm(i.productId) : euros(i.unitCost)}</dd></div>
            <div><dt>${escapeHtml(t('menu.col_margin'))}</dt><dd>${euros(i.unitMarginHt)}</dd></div></dl><p>${klass}</p></div>`;
    }

    function niceStep(raw) {
        const p = Math.pow(10, Math.floor(Math.log10(raw || 1))), f = raw / p;
        return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p;
    }

    // Nuage popularité (x) × marge unitaire HT (y) ; les plats sans coût n'ont pas d'ordonnée et n'y figurent pas.
    function renderMenuScatter(report) {
        const pts = report.items.filter(i => i.unitMarginHt != null);
        if (!pts.length || report.averageUnitMarginHt == null) return '';
        const W = 640, H = 300, L = 52, R = 16, T = 16, B = 40;
        const maxShare = Math.max(report.popularityThreshold * 1.6, ...pts.map(p => p.share)) * 1.08;
        const ys = pts.map(p => p.unitMarginHt).concat(report.averageUnitMarginHt, 0);
        const minY = Math.min(...ys), maxY = Math.max(...ys);
        const spanY = (maxY - minY) || 1;
        const x = (s) => L + (s / maxShare) * (W - L - R);
        const y = (m) => T + (1 - (m - minY) / spanY) * (H - T - B);
        const dots = pts.map(p => `<circle class="menu-dot menu-cls-${p.cls}" data-dish="${escapeHtml(p.productId)}" cx="${x(p.share).toFixed(1)}" cy="${y(p.unitMarginHt).toFixed(1)}" r="7" tabindex="0" role="button" aria-label="${escapeHtml(p.name + ' — ' + t('menu.class_' + p.cls))}"></circle>`).join('');
        const ticks = (max, min = 0) => { const step = niceStep((max - min) / 4); const out = []; for (let v = Math.ceil(min / step) * step; v <= max + 1e-9; v += step) out.push(v); return out; };
        const yTicks = ticks(maxY, minY).map(v => `<line x1="${L}" x2="${W - R}" y1="${y(v).toFixed(1)}" y2="${y(v).toFixed(1)}" class="menu-grid"/><text x="${L - 6}" y="${(y(v) + 4).toFixed(1)}" text-anchor="end" class="menu-axis">${Number(v.toFixed(2))}</text>`).join('');
        const xTicks = ticks(maxShare).map(v => `<text x="${x(v).toFixed(1)}" y="${H - B + 16}" text-anchor="middle" class="menu-axis">${Math.round(v * 100)} %</text>`).join('');
        const quad = `<text x="${W - R - 6}" y="${T + 14}" text-anchor="end" class="menu-quad">${escapeHtml(t('menu.class_Star'))}</text><text x="${L + 6}" y="${T + 14}" class="menu-quad">${escapeHtml(t('menu.class_Puzzle'))}</text><text x="${W - R - 6}" y="${H - B - 6}" text-anchor="end" class="menu-quad">${escapeHtml(t('menu.class_Plowhorse'))}</text><text x="${L + 6}" y="${H - B - 6}" class="menu-quad">${escapeHtml(t('menu.class_Dog'))}</text>`;
        const vx = x(report.popularityThreshold).toFixed(1), hy = y(report.averageUnitMarginHt).toFixed(1);
        return `<svg viewBox="0 0 ${W} ${H}" class="menu-chart" role="img" aria-label="${escapeHtml(t('menu.chart_label'))}">
            <rect x="${L}" y="${T}" width="${W - L - R}" height="${H - T - B}" class="menu-plot"/>
            ${yTicks}${xTicks}${quad}
            <line x1="${vx}" y1="${T}" x2="${vx}" y2="${H - B}" class="menu-ref"/>
            <line x1="${L}" y1="${hy}" x2="${W - R}" y2="${hy}" class="menu-ref"/>
            ${dots}
            <text x="${(L + W - R) / 2}" y="${H - 8}" text-anchor="middle" class="menu-axis">${escapeHtml(t('menu.axis_popularity'))}</text>
            <text x="14" y="${(T + H - B) / 2}" text-anchor="middle" transform="rotate(-90 14 ${(T + H - B) / 2})" class="menu-axis">${escapeHtml(t('menu.axis_margin'))}</text>
        </svg>`;
    }

    // ==================== CATALOG & QUICK-KEYS ====================
    async function loadCatalogData() {
        try {
            const [catRes, prodRes] = await Promise.all([
                fetch('/api/catalog/categories'),
                fetch('/api/catalog/products')
            ]);
            state.categories = await catRes.json();
            state.products = await prodRes.json();

            if (!state.activeCategory || (state.activeCategory !== 'ALL' && !state.categories.some(c => c.id === state.activeCategory))) {
                state.activeCategory = 'ALL';
            }

            renderCatalogTabs();
            renderQuickKeys();
            renderProductsGrid();
            renderCategorySelectOptions();
        } catch (err) {
            console.error('Erreur chargement catalogue:', err);
            showToast(t('order.catalog_load_error'), 'error');
        }
    }

    function renderCatalogTabs() {
        elements.categoryTabsBar.innerHTML = '';

        // Outils de salle : filtre d'allergènes et mode « Ruptures » (tout opérateur)
        const allergenBtn = document.createElement('button');
        allergenBtn.className = `btn-cat-tab catalog-tool${allergenFilterMask ? ' active' : ''}`;
        allergenBtn.innerHTML = `<span>⚠</span> <span>${escapeHtml(t('order.allergen_filter_button'))}</span>`;
        allergenBtn.addEventListener('click', openAllergenFilter);
        elements.categoryTabsBar.appendChild(allergenBtn);
        const stockBtn = document.createElement('button');
        stockBtn.className = `btn-cat-tab catalog-tool${stockOutMode ? ' active' : ''}`;
        stockBtn.title = t('order.out_of_stock_mode_hint');
        stockBtn.setAttribute('aria-pressed', String(stockOutMode));
        stockBtn.innerHTML = `<span>⛔</span> <span>${escapeHtml(t('order.out_of_stock_mode'))}</span>`;
        stockBtn.addEventListener('click', () => {
            stockOutMode = !stockOutMode;
            if (stockOutMode) showToast(t('order.out_of_stock_mode_hint'), 'info');
            renderCatalogTabs();
        });
        elements.categoryTabsBar.appendChild(stockBtn);

        // All items button
        const allBtn = document.createElement('button');
        allBtn.className = `btn-cat-tab ${state.activeCategory === 'ALL' ? 'active' : ''}`;
        allBtn.style.borderInlineStartColor = 'var(--primary)';
        allBtn.style.borderInlineStartWidth = '6px';
        allBtn.innerHTML = `<span>🍽️</span> <span>${t('order.all_menu_tab')}</span>`;
        allBtn.addEventListener('click', () => {
            state.activeCategory = 'ALL';
            state.activeGridPage = 0;
            renderCatalogTabs();
            renderProductsGrid();
        });
        elements.categoryTabsBar.appendChild(allBtn);

        state.categories.forEach(cat => {
            const tabBtn = document.createElement('button');
            tabBtn.className = `btn-cat-tab ${cat.id === state.activeCategory ? 'active' : ''}`;
            tabBtn.style.borderInlineStartColor = cat.colorHex || '#4A90E2';
            tabBtn.style.borderInlineStartWidth = '6px';
            tabBtn.innerHTML = `
                <span>${getCategoryIcon(cat.iconName || cat.name.toLowerCase())}</span>
                <span>${escapeHtml(cat.name)}</span>
                <span class="btn-edit-cat-trigger" data-cat-id="${escapeHtml(cat.id)}" title="${t('common.edit')}" style="margin-inline-start:auto; font-size:0.75rem; opacity:0.6; padding:2px 4px;">✏️</span>
            `;

            tabBtn.addEventListener('click', (e) => {
                if (e.target.closest('.btn-edit-cat-trigger')) {
                    e.stopPropagation();
                    document.getElementById('editCatId').value = cat.id;
                    document.getElementById('editCatName').value = cat.name;
                    document.getElementById('editCatColor').value = cat.colorHex || '#4A90E2';
                    document.getElementById('editCatStation').value = cat.preparationStationId || '';
                    elements.editCategoryModal.classList.add('active');
                    return;
                }
                state.activeCategory = cat.id;
                state.activeGridPage = 0; // Réinitialisation automatique à la Page 1 (Option A)
                renderCatalogTabs();
                renderProductsGrid();
            });
            elements.categoryTabsBar.appendChild(tabBtn);
        });
    }

    function renderQuickKeys() {
        elements.quickKeysBar.innerHTML = '';
        const quickItems = state.products.filter(p => p.isQuickKey && passesAllergenFilter(p));
        quickItems.forEach(prod => {
            const btn = document.createElement('button');
            btn.className = `btn-quick-key${prod.isAvailable === false ? ' product-card-unavailable' : ''}`;
            btn.innerHTML = `<span>⚡</span> <span>${escapeHtml(prod.name)} (${Number(prod.price).toFixed(2)} €)</span>`;
            btn.addEventListener('click', () => activateProduct(prod));
            elements.quickKeysBar.appendChild(btn);
        });
    }

    async function loadGridLayout(categoryId, pageIndex = 0) {
        if (!categoryId) return null;
        const cacheKey = `${categoryId}_page_${pageIndex}`;
        if (state.gridLayouts[cacheKey]) return state.gridLayouts[cacheKey];

        try {
            const res = await fetch(`/api/grid-layouts/${encodeURIComponent(categoryId)}?page=${pageIndex}`);
            if (res.ok) {
                const layout = await res.json();
                state.gridLayouts[cacheKey] = layout;
                localStorage.setItem(`grid_layout_${categoryId}_page_${pageIndex}`, JSON.stringify(layout));
                return layout;
            }
        } catch (err) {
            console.warn(`Fallback cache local pour la grille ${categoryId} (p${pageIndex}):`, err);
            const cached = localStorage.getItem(`grid_layout_${categoryId}_page_${pageIndex}`);
            if (cached) {
                try {
                    const layout = JSON.parse(cached);
                    state.gridLayouts[cacheKey] = layout;
                    return layout;
                } catch (e) {}
            }
        }
        return null;
    }

    let productsGridRun = 0;
    async function renderProductsGrid() {
        const run = ++productsGridRun;
        const currentCategory = state.activeCategory || 'ALL';
        const layout = await loadGridLayout(currentCategory, state.activeGridPage);
        // Appels concurrents (catégorie, SignalR, page) : seul le dernier dessine, sinon la grille est dessinée deux fois.
        if (run !== productsGridRun) return;
        elements.productsGrid.innerHTML = '';

        if (!layout || !layout.slots || layout.slots.length === 0) {
            const filtered = (currentCategory === 'ALL' ? state.products : state.products.filter(p => p.categoryId === currentCategory)).filter(passesAllergenFilter);
            const cols = 4;
            const rows = 4;
            elements.productsGrid.style.setProperty('--grid-cols', cols);
            elements.productsGrid.style.setProperty('--grid-rows', rows);

            const itemsPerPage = cols * rows;
            const totalPages = Math.max(1, Math.ceil(filtered.length / itemsPerPage));
            const currentPage = Math.min(state.activeGridPage, totalPages - 1);
            const pageProducts = filtered.slice(currentPage * itemsPerPage, (currentPage + 1) * itemsPerPage);

            pageProducts.forEach(prod => {
                const card = createProductCardElement(prod);
                elements.productsGrid.appendChild(card);
            });

            for (let i = pageProducts.length; i < itemsPerPage; i++) {
                const emptyEl = document.createElement('div');
                emptyEl.className = 'product-card-empty';
                elements.productsGrid.appendChild(emptyEl);
            }

            renderProductsGridPagination({ totalPages, pageIndex: currentPage });
            return;
        }

        const cols = layout.columnsCount || 4;
        const rows = layout.rowsCount || 4;
        elements.productsGrid.style.setProperty('--grid-cols', cols);
        elements.productsGrid.style.setProperty('--grid-rows', rows);

        const totalSlots = cols * rows;
        const sortedSlots = [...layout.slots].sort((a, b) => a.slotIndex - b.slotIndex);

        for (let i = 0; i < totalSlots; i++) {
            const r = Math.floor(i / cols);
            const c = i % cols;
            const slot = sortedSlots.find(s => s.rowIndex === r && s.columnIndex === c) || {
                rowIndex: r,
                columnIndex: c,
                slotIndex: i,
                productId: null
            };

            if (slot.productId && !slot.isDisabled) {
                const prod = state.products.find(p => p.id === slot.productId) || slot.product;
                if (prod && passesAllergenFilter(prod)) {
                    const card = createProductCardElement(prod, slot);
                    elements.productsGrid.appendChild(card);
                } else {
                    const emptyEl = document.createElement('div');
                    emptyEl.className = 'product-card-empty';
                    elements.productsGrid.appendChild(emptyEl);
                }
            } else {
                const emptyEl = document.createElement('div');
                emptyEl.className = 'product-card-empty';
                elements.productsGrid.appendChild(emptyEl);
            }
        }

        renderProductsGridPagination(layout);
    }

    function renderProductsGridPagination(layout) {
        if (!elements.gridPaginationBar) return;

        const totalPages = (layout && layout.totalPages) ? layout.totalPages : 1;
        const currentPage = (layout && layout.pageIndex !== undefined) ? layout.pageIndex : state.activeGridPage;

        if (totalPages <= 1) {
            elements.gridPaginationBar.style.display = 'none';
            return;
        }

        elements.gridPaginationBar.style.display = 'flex';
        elements.gridPageLabel.textContent = t('order.grid_page_label', { page: currentPage + 1, total: totalPages });
        elements.btnPrevGridPage.disabled = currentPage <= 0;
        elements.btnNextGridPage.disabled = currentPage >= totalPages - 1;

        elements.gridPageDots.innerHTML = '';
        for (let p = 0; p < totalPages; p++) {
            const dot = document.createElement('div');
            dot.className = `grid-page-dot ${p === currentPage ? 'active' : ''}`;
            dot.title = t('order.grid_page_dot_title', { page: p + 1 });
            dot.addEventListener('click', () => {
                state.activeGridPage = p;
                renderProductsGrid();
            });
            elements.gridPageDots.appendChild(dot);
        }
    }

    function setupSalesGridPaginationListeners() {
        if (elements.btnPrevGridPage) {
            elements.btnPrevGridPage.addEventListener('click', () => {
                if (state.activeGridPage > 0) {
                    state.activeGridPage--;
                    renderProductsGrid();
                }
            });
        }

        if (elements.btnNextGridPage) {
            elements.btnNextGridPage.addEventListener('click', async () => {
                const layout = await loadGridLayout(state.activeCategory, state.activeGridPage);
                const totalPages = layout ? layout.totalPages : 1;
                if (state.activeGridPage < totalPages - 1) {
                    state.activeGridPage++;
                    renderProductsGrid();
                }
            });
        }

        // Tactile Touch Swipe Support (Left/Right)
        if (elements.productsGrid) {
            let touchStartX = 0;
            let touchStartY = 0;

            elements.productsGrid.addEventListener('touchstart', (e) => {
                if (e.touches && e.touches.length > 0) {
                    touchStartX = e.touches[0].clientX;
                    touchStartY = e.touches[0].clientY;
                }
            }, { passive: true });

            elements.productsGrid.addEventListener('touchend', async (e) => {
                if (e.changedTouches && e.changedTouches.length > 0) {
                    const deltaX = e.changedTouches[0].clientX - touchStartX;
                    const deltaY = e.changedTouches[0].clientY - touchStartY;

                    // Horizontal swipe threshold: > 50px horizontal and < 40px vertical
                    if (Math.abs(deltaX) > 50 && Math.abs(deltaY) < 40) {
                        const layout = await loadGridLayout(state.activeCategory, state.activeGridPage);
                        const totalPages = layout ? layout.totalPages : 1;

                        if (deltaX < 0 && state.activeGridPage < totalPages - 1) {
                            // Swipe Left -> Next Page
                            state.activeGridPage++;
                            renderProductsGrid();
                        } else if (deltaX > 0 && state.activeGridPage > 0) {
                            // Swipe Right -> Prev Page
                            state.activeGridPage--;
                            renderProductsGrid();
                        }
                    }
                }
            }, { passive: true });
        }
    }

    // ==================== ALLERGÈNES ET RUPTURES ====================
    // Ordre figé = bits 0 à 13 du masque serveur (Allergens.cs, miroir Swift : Allergens.swift).
    const ALLERGEN_KEYS = ['gluten', 'crustaceans', 'eggs', 'fish', 'peanuts', 'soy', 'milk', 'nuts', 'celery', 'mustard', 'sesame', 'sulphites', 'lupin', 'molluscs'];
    let allergenFilterMask = 0;
    let stockOutMode = false;

    function allergenList(mask) {
        return ALLERGEN_KEYS.filter((_, i) => mask & (1 << i)).map(k => t('allergen.' + k)).join(', ');
    }

    /** Client allergique : seuls les plats déclarés sans l'allergène restent proposés (non renseigné = masqué, par prudence). */
    function passesAllergenFilter(prod) {
        return !allergenFilterMask || (prod.allergensDeclared && !(prod.allergenMask & allergenFilterMask));
    }

    function allergenLineHtml(prod) {
        if (!prod.allergensDeclared) return `<div class="product-allergens unknown">${escapeHtml(t('order.allergens_unknown'))}</div>`;
        if (prod.allergenMask) return `<div class="product-allergens">⚠ ${escapeHtml(allergenList(prod.allergenMask))}</div>`;
        return `<div class="product-allergens none">${escapeHtml(t('order.allergens_none'))}</div>`;
    }

    function applyAvailability(productId, isAvailable) {
        const p = state.products.find(x => x.id === productId);
        if (!p || p.isAvailable === isAvailable) return;
        p.isAvailable = isAvailable;
        renderQuickKeys();
        renderProductsGrid();
    }

    async function toggleProductAvailability(prod) {
        const next = prod.isAvailable === false; // en rupture -> remis en vente, sinon rupture
        try {
            const res = await fetch(`/api/catalog/products/${prod.id}/availability`, {
                method: 'PUT',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ isAvailable: next })
            });
            if (!res.ok) throw new Error(`HTTP ${res.status}`);
            applyAvailability(prod.id, next);
            showToast(t(next ? 'order.product_set_available' : 'order.product_set_unavailable', { name: prod.name }), next ? 'success' : 'warning');
        } catch (err) {
            console.error('Erreur changement de disponibilité:', err);
            showToast(t('order.availability_error'), 'error');
        }
    }

    /** Touche sur un plat : bascule la rupture en mode « Ruptures », refuse un plat en rupture, sinon l'ajoute. */
    function activateProduct(prod) {
        if (stockOutMode) { toggleProductAvailability(prod); return; }
        if (prod.isAvailable === false) {
            showToast(t('order.product_unavailable_toast', { name: prod.name }), 'warning');
            return;
        }
        handleProductClick(prod, usesTableOrdering() ? state.activeCourse : 'Direct');
    }

    /** Cases d'allergènes de l'éditeur de produit ; désactivées tant que « renseignés » n'est pas coché. */
    function renderEditAllergens(p) {
        const declared = document.getElementById('editProdAllergensDeclared');
        const grid = document.getElementById('editProdAllergens');
        declared.checked = !!p.allergensDeclared;
        grid.innerHTML = ALLERGEN_KEYS.map((k, i) => `
            <label class="allergen-chip-check">
                <input type="checkbox" data-bit="${i}" ${p.allergenMask & (1 << i) ? 'checked' : ''} ${p.allergensDeclared ? '' : 'disabled'}>
                <span>${escapeHtml(t('allergen.' + k))}</span>
            </label>`).join('');
        declared.onchange = () => grid.querySelectorAll('input').forEach(cb => { cb.disabled = !declared.checked; });
    }

    function readEditAllergens() {
        const declared = document.getElementById('editProdAllergensDeclared').checked;
        let mask = 0;
        document.querySelectorAll('#editProdAllergens input:checked').forEach(cb => { mask |= 1 << Number(cb.dataset.bit); });
        return { declared, mask: declared ? mask : 0 };
    }

    function cartAllergenLine(item) {
        const p = state.products.find(x => x.id === item.product.id);
        return p && p.allergensDeclared && p.allergenMask
            ? `<div class="cart-item-allergens">⚠ ${escapeHtml(allergenList(p.allergenMask))}</div>` : '';
    }

    function refreshCatalogView() {
        renderCatalogTabs();
        renderQuickKeys();
        renderProductsGrid();
    }

    function openAllergenFilter() {
        document.getElementById('allergenFilterModal')?.remove();
        const overlay = document.createElement('div');
        overlay.className = 'modal-overlay active';
        overlay.id = 'allergenFilterModal';
        overlay.innerHTML = `
            <div class="modal-card">
                <div class="modal-header"><h3>${escapeHtml(t('order.allergen_filter_title'))}</h3></div>
                <div style="padding:20px; display:flex; flex-direction:column; gap:14px;">
                    <p class="text-muted" style="margin:0;">${escapeHtml(t('order.allergen_filter_hint'))}</p>
                    <div class="allergen-grid">${ALLERGEN_KEYS.map((k, i) => {
                        const on = !!(allergenFilterMask & (1 << i));
                        return `<button type="button" class="allergen-chip${on ? ' active' : ''}" data-bit="${i}" aria-pressed="${on}">${escapeHtml(t('allergen.' + k))}</button>`;
                    }).join('')}</div>
                    <div style="display:flex; justify-content:flex-end; gap:10px;">
                        <button type="button" class="btn-archive" data-act="clear">${escapeHtml(t('order.allergen_filter_clear'))}</button>
                        <button type="button" class="btn-primary" data-act="done" style="padding:10px 20px; font-weight:700;">${escapeHtml(t('order.allergen_filter_done'))}</button>
                    </div>
                </div>
            </div>`;
        overlay.addEventListener('click', (e) => {
            const chip = e.target.closest('.allergen-chip');
            if (chip) {
                allergenFilterMask ^= 1 << Number(chip.dataset.bit);
                const on = !!(allergenFilterMask & (1 << Number(chip.dataset.bit)));
                chip.classList.toggle('active', on);
                chip.setAttribute('aria-pressed', String(on));
                refreshCatalogView();
                return;
            }
            const act = e.target.closest('[data-act]')?.dataset.act;
            if (act === 'clear') {
                allergenFilterMask = 0;
                overlay.remove();
                refreshCatalogView();
            } else if (act === 'done' || e.target === overlay) {
                overlay.remove();
            }
        });
        document.body.appendChild(overlay);
    }

    function createProductCardElement(prod, slot = null) {
        const card = document.createElement('div');
        card.className = 'product-card';
        if (prod.isAvailable === false) card.classList.add('product-card-unavailable');
        const color = (slot && slot.customColorHex) || prod.colorHex;
        if (color) {
            card.style.borderTop = `4px solid ${color}`;
        }
        const displayName = (slot && slot.customLabel) ? slot.customLabel : prod.name;
        const hasOptions = prod.modifierGroups && prod.modifierGroups.length > 0;

        // Check if Happy Hour is active for this product
        const hhItem = state.happyHour && state.happyHour.isActive ? state.happyHour.pricingTable[prod.id] : null;

        let priceHtml = `<div class="product-price">${Number(prod.price).toFixed(2)} €</div>`;
        if (hhItem && hhItem.happyHourPrice < hhItem.standardPrice) {
            priceHtml = `
                <div class="product-price-hh-container">
                    <span class="product-price-strike">${Number(hhItem.standardPrice).toFixed(2)} €</span>
                    <span class="product-price-hh">🍻 ${Number(hhItem.happyHourPrice).toFixed(2)} €</span>
                </div>
            `;
        }

        card.innerHTML = `
            <div class="product-card-top">
                <span class="product-badge-station">${escapeHtml(prod.preparationStationId || 'HOT')}</span>
                ${prod.isAvailable === false ? `<span class="stockout-badge">${escapeHtml(t('order.out_of_stock_badge'))}</span>` : ''}
                ${hasOptions ? `<span style="font-size:0.68rem; background:rgba(95,102,112, 0.9); color:white; padding:2px 6px; border-radius:4px; font-weight:700; box-shadow:0 2px 4px rgba(0,0,0,0.3);">⚙️ Options</span>` : ''}
            </div>
            <div class="product-name">${escapeHtml(displayName)}</div>
            ${allergenLineHtml(prod)}
            ${priceHtml}
        `;
        card.addEventListener('pointerdown', () => {
            card.style.transform = 'scale(0.95)';
        });
        card.addEventListener('pointerup', () => {
            card.style.transform = '';
        });
        card.addEventListener('click', () => activateProduct(prod));
        return card;
    }

    // ==================== MODIFIERS & PAID EXTRAS (NF525 COMPLIANT) ====================
    let currentModifierProduct = null;
    let currentModifierCourse = 'Direct';
    let currentSelectedModifiers = [];

    function handleProductClick(prod, course = 'Direct') {
        if (prod.modifierGroups && prod.modifierGroups.length > 0) {
            openModifiersModal(prod, course);
        } else {
            addToCart(prod, course);
        }
    }

    function openModifiersModal(prod, course = 'Direct') {
        currentModifierProduct = prod;
        currentModifierCourse = course;
        currentSelectedModifiers = [];

        elements.modifiersModalTitle.textContent = prod.name;
        elements.modifiersModalSubtitle.textContent = t('order.modifier_base_price', { price: Number(prod.price).toFixed(2), vat: prod.taxRatePercent || 10 });
        elements.inputModifiersComment.value = '';
        elements.modifiersGroupsContainer.innerHTML = '';

        prod.modifierGroups.forEach(group => {
            const groupCard = document.createElement('div');
            groupCard.className = 'modifier-group-card';
            groupCard.style.cssText = 'background:rgb(var(--veil) / 0.03); border:1px solid rgb(var(--veil) / 0.08); border-radius:8px; padding:14px;';

            const header = document.createElement('div');
            header.style.cssText = 'display:flex; justify-content:space-between; align-items:center; margin-bottom:12px;';
            header.innerHTML = `
                <div style="font-weight:700; color:var(--text-main); font-size:0.95rem;">${escapeHtml(group.groupName)}</div>
                <span style="font-size:0.75rem; font-weight:600; padding:2px 8px; border-radius:4px; ${group.isMandatory ? 'background:rgba(185,119,14, 0.15); color:var(--accent); border:1px solid rgba(185,119,14, 0.3);' : 'background:rgb(var(--veil) / 0.1); color:var(--text-muted);'}">
                    ${group.isSingleChoice ? (group.isMandatory ? t('order.modifier_choice_required') : t('order.modifier_choice_max')) : (group.minSelections > 0 ? t('order.modifier_min_selections', { min: group.minSelections }) : t('order.modifier_optional'))}
                </span>
            `;
            groupCard.appendChild(header);

            const optionsGrid = document.createElement('div');
            optionsGrid.style.cssText = 'display:grid; grid-template-columns:repeat(auto-fill, minmax(140px, 1fr)); gap:10px;';

            group.options.forEach(opt => {
                const isPreSelected = opt.isDefault || false;
                if (isPreSelected) {
                    currentSelectedModifiers.push({
                        groupId: group.id,
                        optionId: opt.id,
                        optionName: opt.name,
                        extraPrice: Number(opt.extraPrice) || 0
                    });
                }

                const optBtn = document.createElement('button');
                optBtn.type = 'button';
                optBtn.className = `btn-modifier-option ${isPreSelected ? 'selected' : ''}`;
                optBtn.setAttribute('data-group-id', group.id);
                optBtn.setAttribute('data-option-id', opt.id);
                optBtn.style.cssText = `
                    display:flex; flex-direction:column; align-items:flex-start; justify-content:center;
                    padding:10px 12px; border-radius:8px; cursor:pointer; text-align:start; transition:all 0.15s ease;
                    border: 1px solid ${isPreSelected ? 'var(--primary)' : 'rgb(var(--veil) / 0.1)'};
                    background: ${isPreSelected ? 'rgb(var(--veil) / 0.15)' : 'color-mix(in srgb, var(--sheet) 60%, transparent)'};
                    color: ${isPreSelected ? 'var(--primary)' : 'var(--text-main)'};
                `;

                optBtn.innerHTML = `
                    <span style="font-weight:600; font-size:0.85rem; line-height:1.2;">${escapeHtml(opt.name)}</span>
                    ${Number(opt.extraPrice) > 0 ? `<span style="font-size:0.75rem; color:var(--success); font-weight:700; margin-top:4px;">+${Number(opt.extraPrice).toFixed(2)} €</span>` : `<span style="font-size:0.7rem; color:var(--text-dim); margin-top:4px;">${t('order.modifier_included')}</span>`}
                `;

                optBtn.addEventListener('click', () => {
                    const isAlreadySelected = currentSelectedModifiers.some(m => m.optionId === opt.id);
                    if (group.isSingleChoice) {
                        currentSelectedModifiers = currentSelectedModifiers.filter(m => m.groupId !== group.id);
                        if (!isAlreadySelected || group.isMandatory) {
                            currentSelectedModifiers.push({
                                groupId: group.id,
                                optionId: opt.id,
                                optionName: opt.name,
                                extraPrice: Number(opt.extraPrice) || 0
                            });
                        }
                    } else {
                        if (isAlreadySelected) {
                            currentSelectedModifiers = currentSelectedModifiers.filter(m => m.optionId !== opt.id);
                        } else {
                            const currentCount = currentSelectedModifiers.filter(m => m.groupId === group.id).length;
                            if (group.maxSelections > 0 && currentCount >= group.maxSelections) {
                                showToast(t('order.modifier_max_warning', { max: group.maxSelections, group: group.groupName }), 'warning');
                                return;
                            }
                            currentSelectedModifiers.push({
                                groupId: group.id,
                                optionId: opt.id,
                                optionName: opt.name,
                                extraPrice: Number(opt.extraPrice) || 0
                            });
                        }
                    }

                    optionsGrid.querySelectorAll('.btn-modifier-option').forEach(b => {
                        const bOptId = b.getAttribute('data-option-id');
                        const sel = currentSelectedModifiers.some(m => m.optionId === bOptId);
                        b.style.border = `1px solid ${sel ? 'var(--primary)' : 'rgb(var(--veil) / 0.1)'}`;
                        b.style.background = sel ? 'rgb(var(--veil) / 0.15)' : 'color-mix(in srgb, var(--sheet) 60%, transparent)';
                        b.style.color = sel ? 'var(--primary)' : 'var(--text-main)';
                    });

                    updateModifiersModalTotals();
                });

                optionsGrid.appendChild(optBtn);
            });

            groupCard.appendChild(optionsGrid);
            elements.modifiersGroupsContainer.appendChild(groupCard);
        });

        updateModifiersModalTotals();
        elements.modifiersModal.classList.add('active');
    }

    function updateModifiersModalTotals() {
        if (!currentModifierProduct) return;
        const totalExtra = currentSelectedModifiers.reduce((sum, m) => sum + m.extraPrice, 0);
        const effectivePrice = Number(currentModifierProduct.price) + totalExtra;

        elements.lblModifiersExtraTotal.textContent = `+${totalExtra.toFixed(2)} €`;
        elements.lblModifiersEffectivePrice.textContent = `${effectivePrice.toFixed(2)} €`;
    }

    function addToCart(product, course = 'Direct', selectedModifiers = [], modifiersPriceExtra = 0, kitchenComment = '') {
        const modStrings = selectedModifiers.map(m => m.extraPrice > 0 ? `${m.optionName} (+${m.extraPrice.toFixed(2)} €)` : m.optionName);
        const modKey = modStrings.slice().sort().join('|');

        // Resolve Happy Hour price for product if active
        let effectiveUnitPrice = Number(product.price);
        let isHhApplied = false;
        let originalUnitPrice = null;
        let scheduleId = null;

        const isTakeaway = isTakeawayMode();
        const hhAllowed = !isTakeaway || (state.happyHour && state.happyHour.appliesToTakeaway);

        if (state.happyHour && state.happyHour.isActive && hhAllowed) {
            const hhItem = state.happyHour.pricingTable[product.id];
            if (hhItem && hhItem.happyHourPrice < hhItem.standardPrice) {
                effectiveUnitPrice = hhItem.happyHourPrice;
                isHhApplied = true;
                originalUnitPrice = hhItem.standardPrice;
                scheduleId = state.happyHour.activeScheduleId;
            }
        }

        // Siège actif posé sur la ligne : deux mêmes produits à deux sièges restent deux lignes.
        const seatNumber = usesTableOrdering() ? state.activeSeat : null;
        const existing = state.cart.find(item =>
            item.product.id === product.id &&
            !item.lineId &&
            item.course === course &&
            (item.seatNumber ?? null) === seatNumber &&
            item.isHappyHourApplied === isHhApplied &&
            (item.product.price === effectiveUnitPrice) &&
            (item.modifiersPriceExtra || 0) === modifiersPriceExtra &&
            (item.modifiers || []).slice().sort().join('|') === modKey &&
            (item.kitchenComment || '') === kitchenComment
        );

        if (existing) {
            existing.quantity += 1;
        } else {
            state.cart.push({
                product: {
                    id: product.id,
                    name: product.name,
                    price: effectiveUnitPrice,
                    taxRatePercent: product.taxRatePercent || 10.0,
                    taxRateTakeawayPercent: product.taxRateTakeawayPercent ?? null,
                    preparationStationId: product.preparationStationId || null
                },
                quantity: 1,
                course: course,
                seatNumber: seatNumber,
                isDispatched: false,
                isComp: false,
                discountPercent: 0,
                discountAmount: 0,
                isHappyHourApplied: isHhApplied,
                originalUnitPrice: originalUnitPrice,
                appliedHappyHourScheduleId: scheduleId,
                modifiers: modStrings,
                modifiersPriceExtra: modifiersPriceExtra,
                kitchenComment: kitchenComment
            });
        }
        renderCart();
        showToast(t('order.item_added_toast', { name: product.name, course: courseLabel(course) }), 'success');
    }

    // ==================== AUTO-SAVE & TABLE RECALL ====================
    // Verrou réel : la session (jeton, opérateur, hub SignalR) est détruite, le PIN est redemandé.
    function lockTerminal() {
        state.token = null;
        state.operator = null;
        sessionLoad = null;
        sessionLoaded = false;
        try { localStorage.removeItem('pos_jwt_token'); } catch { /* stockage indisponible */ }
        fetch('/api/auth/logout', { method: 'POST' }).catch(() => { }); // efface le cookie HttpOnly
        if (posConnection) {
            posConnection.stop().catch(() => { });
            posConnectionStarted = false;
        }
        elements.pinLockModal.classList.add('active');
        state.pinInput = '';
        updatePinDots();
    }

    // Données protégées d'une session : appelée au démarrage (jeton existant) et après un PIN ; une seule exécution à la fois.
    let sessionLoad = null;
    let sessionLoaded = false; // vrai une fois la session chargée (PIN validé pendant init() : init() ne recharge pas)
    function loadSessionData() {
        return sessionLoad ??= (async () => {
            try {
                // Le terminal démarre sur le comptoir : on charge sa commande en cours (articles, destination).
                if (state.activeTable === 'Comptoir') await openDirectCounterOrder(state.destination || 'Takeaway');
                else if (state.activeTable) await loadActiveTableOrder(state.activeTable);
                await loadFloorPlanData();
                await loadKdsData();
                await loadAdminData();
                await loadNetworkSyncData();
                await updateHeldQueueCount();
                sessionLoaded = true;
            } finally {
                sessionLoad = null;
            }
        })();
    }

    // Plus de connexion implicite : seul le PIN saisi par l'opérateur ouvre une session.
    async function ensureAuthToken() {
        return state.token || null;
    }

    /**
     * Enregistre les articles en brouillon (sans lineId) côté serveur.
     * L'API ne permet que l'ajout de lignes : les brouillons restent donc modifiables localement
     * et ne sont envoyés qu'au moment utile (envoi cuisine, paiement, remise, attente, transfert,
     * changement de table ou fermeture de la page). Renvoie true si tout est enregistré.
     */
    async function saveActiveCartToServer(options = {}) {
        if (!state.activeTable) return true;
        const drafts = state.cart.filter(i => !i.lineId);
        if (drafts.length === 0) return true;

        const courseMap = { 'Direct': 0, 'Suite': 1, 'Dessert': 2, 'OnDemand': 3 };
        const itemsPayload = drafts.map(i => {
            const modifiers = (i.modifiers || []).slice();
            if (i.kitchenComment && i.kitchenComment.trim()) {
                modifiers.push(`💬 ${i.kitchenComment.trim()}`);
            }
            return {
                productId: i.product.id,
                productName: i.product.name,
                quantity: i.quantity,
                unitPrice: i.product.price,
                taxRatePercent: i.product.taxRatePercent || 10.0,
                taxRateTakeawayPercent: i.product.taxRateTakeawayPercent ?? null,
                preparationStationId: i.product.preparationStationId || null,
                modifiers: modifiers,
                modifiersPriceExtra: i.modifiersPriceExtra || 0,
                course: courseMap[i.course] || 0,
                seatNumber: i.seatNumber ?? null,
                isHappyHourApplied: !!i.isHappyHourApplied,
                originalUnitPrice: i.originalUnitPrice || null,
                appliedHappyHourScheduleId: i.appliedHappyHourScheduleId || null
            };
        });

        const table = state.activeTable;
        const isCounter = table === 'Comptoir';
        const wantedDestination = isCounter ? destinationToEnum(state.destination) : destinationToEnum('EatIn');

        try {
            await ensureAuthToken();
            const itemsBody = { items: itemsPayload };
            const res = await fetch(`/api/tables/${encodeURIComponent(table)}/items`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'Idempotency-Key': intentKey(`items:${table}`, itemsBody) },
                body: JSON.stringify(itemsBody),
                keepalive: !!options.keepalive
            });
            intentAttempts.delete(`items:${table}`); // réponse reçue : l'intention suivante aura sa clé
            if (!res.ok) {
                if (!options.keepalive) showToast(t('order.save_ticket_error', { status: res.status }), 'error');
                return false;
            }
            if (options.keepalive) return true;

            const data = await res.json();
            // Le serveur a pris en compte tous les brouillons : on repart de sa version du ticket.
            if (state.activeTable === table) {
                state.cart = state.cart.filter(i => i.lineId || !drafts.includes(i));
                hydrateCartFromOrder(data, true);
            }
            // Le serveur crée les commandes « À emporter » par défaut ; une table est servie sur place.
            if (data && data.orderId && data.destination !== wantedDestination) {
                const switched = await fetch(`/api/orders/${data.orderId}/destination`, {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ destination: wantedDestination })
                });
                if (!switched.ok) {
                    state.destination = destinationFromEnum(data.destination);
                    updateDestinationToggleUI();
                    await showServerError(switched, 'order.discount_apply_error');
                }
            }
            renderCart();
            return true;
        } catch (err) {
            console.error('Erreur enregistrement du ticket:', err);
            if (!options.keepalive) showToast(t('order.save_ticket_network_error'), 'error');
            return false;
        }
    }

    // Filet de sécurité : les brouillons sont envoyés si la page est fermée ou masquée.
    window.addEventListener('pagehide', () => { saveActiveCartToServer({ keepalive: true }); });
    document.addEventListener('visibilitychange', () => {
        if (document.visibilityState === 'hidden') saveActiveCartToServer();
    });

    async function loadActiveTableOrder(tableNumber) {
        const switching = state.activeTable && state.activeTable !== tableNumber;
        // Avant de quitter une table, ses brouillons sont enregistrés côté serveur.
        if (switching) {
            await saveActiveCartToServer();
            state.cart = [];
            state.amountPaid = 0;
            state.splitPlan = null;
        }

        state.activeTable = tableNumber;
        elements.activeTableBadge.textContent = t('order.table_label', { number: tableNumber });

        try {
            await ensureAuthToken();
            const res = await fetch(`/api/tables/${encodeURIComponent(tableNumber)}/order`);

            if (res.ok) {
                const orderData = await res.json();
                state.activeCovers = orderData.coversCount || 2;
                elements.activeCoversBadge.textContent = t('order.covers_badge', { count: state.activeCovers });
                hydrateCartFromOrder(orderData, true);
                state.destination = destinationFromEnum(orderData.destination);
                updateDestinationToggleUI();
                renderCart();
            } else if (res.status === 404) {
                // Aucune commande enregistrée : une table est servie sur place, le comptoir garde son mode (à emporter après une table).
                if (tableNumber !== 'Comptoir') state.destination = 'EatIn';
                else if (switching) state.destination = 'Takeaway';
                updateDestinationToggleUI();
                state.activeOrderId = null;
                state.globalDiscount = null;
                state.amountPaid = 0;
                state.cart = state.cart.filter(i => !i.lineId);
                state.activeCovers = 2;
                elements.activeCoversBadge.textContent = t('order.covers_badge_free', { count: state.activeCovers });
                renderCart();
            } else if (res.status === 401) {
                // Non authentifié : on ne vide pas le panier, le terminal redemande le PIN.
                console.warn(`Rappel table ${tableNumber} refusé (401 Non Authentifié). Authentification requise.`);
            } else {
                showToast(t('order.table_recall_error', { status: res.status, table: tableNumber }), 'error');
            }
        } catch (err) {
            console.error('Erreur rappel table:', err);
            showToast(t('order.table_load_error', { table: tableNumber }), 'error');
        }
    }

    // Enum serveur OrderDestination : Takeaway = 0, EatIn = 1.
    function destinationToEnum(dest) {
        return dest === 'EatIn' ? 1 : 0;
    }

    function destinationFromEnum(value) {
        return value === 1 || value === 'EatIn' ? 'EatIn' : 'Takeaway';
    }

    function isTakeawayMode() {
        return state.destination === 'Takeaway';
    }

    /** Ligne de commande serveur → ligne de panier (enregistrée : porte un lineId). */
    function mapServerLine(line) {
        return {
            lineId: line.lineId,
            product: {
                id: line.productId,
                name: line.productName,
                price: line.unitPrice,
                taxRatePercent: line.taxRatePercent,
                taxRateTakeawayPercent: line.taxRateTakeawayPercent,
                preparationStationId: line.preparationStationId
            },
            quantity: line.quantity,
            course: typeof line.course === 'number' ? getCourseNameFromEnum(line.course) : (line.course || 'Direct'),
            seatNumber: line.seatNumber ?? null,
            isDispatched: line.isDispatched,
            isComp: line.isComp || false,
            discountPercent: line.discountPercent || 0,
            discountAmount: line.discountAmount || 0,
            isHappyHourApplied: line.isHappyHourApplied || false,
            originalUnitPrice: line.originalUnitPrice || null,
            appliedHappyHourScheduleId: line.appliedHappyHourScheduleId || null,
            modifiers: line.modifiersSummary || [],
            modifiersPriceExtra: Number(line.modifiersPriceExtra) || 0,
            netAmount: Number(line.netAmount) || 0,
            paidAmount: Number(line.paidAmount) || 0
        };
    }

    /** Recharge le panier depuis une commande serveur en conservant les brouillons non enregistrés. */
    function hydrateCartFromOrder(orderData, keepDrafts = true) {
        const drafts = keepDrafts ? state.cart.filter(i => !i.lineId) : [];
        state.activeOrderId = orderData.orderId;
        state.globalDiscount = orderData.globalDiscountType !== null && orderData.globalDiscountType !== undefined ? {
            type: orderData.globalDiscountType,
            value: orderData.globalDiscountValue,
            reason: orderData.globalDiscountReason
        } : null;
        state.cart = (orderData.lines || []).map(mapServerLine).concat(drafts);
        // Commande en partie réglée (note partagée, part annulée) : le serveur fait foi pour le reste dû (TTC + pourboire conservé − réglé).
        if (typeof orderData.amountDueTtc === 'number') {
            state.amountPaid = Math.max(0, Math.round((Number(orderData.totalTtcAmount || 0) - orderData.amountDueTtc) * 100) / 100);
        }
    }

    function getCourseNameFromEnum(val) {
        const map = ['Direct', 'Suite', 'Dessert', 'OnDemand'];
        return map[val] || 'Direct';
    }

    function cycleCourse(currentCourse) {
        const order = ['Direct', 'Suite', 'Dessert'];
        const nextIdx = (order.indexOf(currentCourse) + 1) % order.length;
        return order[nextIdx];
    }

    /** Libellé affiché pour un service : la valeur interne (envoyée au serveur) n'est pas traduite. */
    function courseLabel(course) {
        if (course === 'Suite') return t('order.course_suite');
        if (course === 'Dessert') return t('order.course_dessert');
        if (course === 'OnDemand') return t('order.course_ondemand');
        return t('order.course_direct');
    }

    // ==================== SIÈGES & SUITE ACTIVE (prise de commande à table) ====================
    /** Prise de commande à table (pas le comptoir) : sièges et suite active s'y appliquent. */
    function usesTableOrdering() {
        return !!state.activeTable && state.activeTable !== 'Comptoir';
    }

    const MAX_SEAT = 99;
    let seatContextTable = null;
    let seatContextHadLines = false;
    /** Nouveau ticket (autre table, ou ticket vidé) : siège actif « Partagé », suite active Direct, sièges ajoutés oubliés. */
    function syncTicketContext() {
        const table = state.activeTable || null;
        if (table !== seatContextTable || (seatContextHadLines && state.cart.length === 0)) {
            state.activeSeat = null;
            state.activeCourse = 'Direct';
            state.addedSeats = 0;
            seatContextTable = table;
        }
        seatContextHadLines = state.cart.length > 0;
        renderCourseSelector();
    }

    function maxUsedSeat() {
        return state.cart.reduce((max, item) => Math.max(max, item.seatNumber || 0), 0);
    }

    /** Ticket groupé par siège dès qu'une ligne a un siège ou que « + Siège » a été touché ; sinon liste plate comme avant. */
    function seatsInUse() {
        return usesTableOrdering() && (state.addedSeats > 0 || state.cart.some(item => item.seatNumber != null));
    }

    /** Sièges proposés : 1..max(couverts, plus grand siège utilisé, sièges ajoutés). */
    function seatList() {
        const count = Math.min(MAX_SEAT, Math.max(Number(state.activeCovers) || 0, maxUsedSeat(), state.addedSeats));
        return Array.from({ length: count }, (_, i) => i + 1);
    }

    function seatLabel(seat) {
        return seat == null ? t('order.seat_shared') : t('order.seat_n', { n: seat });
    }

    function addSeat() {
        const next = Math.max(Number(state.activeCovers) || 0, maxUsedSeat(), state.addedSeats) + 1;
        if (next > MAX_SEAT) return;
        state.addedSeats = next;
        state.activeSeat = next;
        renderCart();
    }

    /**
     * Change le siège d'une ligne non envoyée : vers le siège actif s'il diffère, sinon vers le suivant (Partagé → 1 → 2 … → Partagé).
     * Brouillon : localement. Ligne enregistrée : route /seat, puis relecture de la table. Ligne envoyée : siège figé.
     */
    async function changeLineSeat(item) {
        if (item.isDispatched) {
            showToast(t('order.seat_locked_warning'), 'warning');
            return;
        }
        const current = item.seatNumber ?? null;
        const choices = [null, ...seatList()];
        const target = current !== state.activeSeat ? state.activeSeat : choices[(choices.indexOf(current) + 1) % choices.length];
        if (item.lineId) {
            try {
                const res = await fetch(`/api/orders/${encodeURIComponent(state.activeOrderId)}/items/${encodeURIComponent(item.lineId)}/seat`, {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ seatNumber: target })
                });
                if (!res.ok) {
                    await showServerError(res, 'order.seat_change_error');
                    return;
                }
            } catch {
                showToast(t('order.seat_change_error'), 'error');
                return;
            }
        }
        item.seatNumber = target;
        renderCart();
        showToast(t('order.seat_changed_toast', { seat: seatLabel(target) }), 'info');
    }

    /** Sélecteur de suite au-dessus de la grille : les produits ajoutés prennent la suite active. */
    function renderCourseSelector() {
        const bar = document.getElementById('courseSelectorBar');
        if (!bar) return;
        bar.hidden = !usesTableOrdering();
        bar.querySelectorAll('[data-course]').forEach(btn => {
            const active = btn.dataset.course === state.activeCourse;
            btn.classList.toggle('active', active);
            btn.setAttribute('aria-pressed', String(active));
        });
    }

    /** Lignes du ticket : liste plate, ou groupes « Partagé » puis Siège 1, 2… avec en-têtes touchables (siège actif). */
    function appendCartRows(rows) {
        const list = elements.cartItemsList;
        if (!seatsInUse()) {
            rows.forEach(r => list.appendChild(r.row));
        } else {
            if (state.cart.length === 0) list.innerHTML = '';
            for (const seat of [null, ...seatList()]) {
                const header = document.createElement('button');
                header.type = 'button';
                header.className = `seat-header${state.activeSeat === seat ? ' active' : ''}`;
                header.dataset.seat = seat == null ? '' : String(seat);
                header.setAttribute('aria-pressed', String(state.activeSeat === seat));
                header.textContent = seatLabel(seat);
                header.addEventListener('click', () => {
                    state.activeSeat = seat;
                    renderCart();
                });
                list.appendChild(header);
                rows.filter(r => (r.item.seatNumber ?? null) === seat).forEach(r => list.appendChild(r.row));
            }
        }
        if (usesTableOrdering() && Math.max(Number(state.activeCovers) || 0, maxUsedSeat(), state.addedSeats) < MAX_SEAT) {
            const add = document.createElement('button');
            add.type = 'button';
            add.className = 'btn-add-seat';
            add.id = 'btnAddSeat';
            add.textContent = t('order.add_seat');
            add.addEventListener('click', addSeat);
            list.appendChild(add);
        }
    }

    /** Libellés d'action : « Envoyer – N articles » (lignes pas encore envoyées) et « Payer – reste à payer ». */
    function renderActionLabels() {
        const pending = state.cart.filter(item => !item.isDispatched).reduce((n, item) => n + item.quantity, 0);
        const sendText = pending === 0 ? t('order.send_kitchen_none')
            : t(pending === 1 ? 'order.send_kitchen_count_one' : 'order.send_kitchen_count', { count: pending });
        const payText = t('order.pay_amount', { amount: `${getAmountDue().toFixed(2)} €` });
        for (const btn of [elements.btnSendKitchen, elements.btnCartBarKitchen]) {
            const label = btn.querySelector('[data-i18n="order.send_kitchen_label"]');
            if (label) label.textContent = sendText;
            btn.disabled = pending === 0;
        }
        for (const btn of [elements.btnPayModal, elements.btnCartBarPay]) {
            const label = btn.querySelector('[data-i18n="order.pay_label"]');
            if (label) label.textContent = payText;
        }
    }

    function renderCart() {
        syncTicketContext();
        elements.cartItemsList.innerHTML = '';
        document.getElementById('btnPayByItem').style.display = state.activeTable === 'Comptoir' ? 'none' : '';
        const centsByRate = new Map(); // taux de TVA effectif -> TTC des lignes en centimes, avant remise de commande
        const seatMode = seatsInUse();
        const rows = [];
        if (state.cart.length === 0) {
            elements.cartItemsList.innerHTML = `
                <div style="text-align:center;color:var(--text-dim);padding:40px 10px;">
                    <div style="font-size:2.5rem;margin-bottom:8px;">🍽️</div>
                    <strong>${t('order.cart_empty_title', { table: escapeHtml(state.activeTable) })}</strong>
                    <div style="font-size:0.8rem;margin-top:4px;">${t('order.cart_empty_hint')}</div>
                </div>
            `;
        }

        state.cart.forEach((item, index) => {
            const unitPrice = Number(item.product.price || 0) + Number(item.modifiersPriceExtra || 0);
            let lineTtc = item.isComp ? 0 : (unitPrice * item.quantity);
            if (item.discountPercent > 0 && !item.isComp) {
                lineTtc = lineTtc * (1.0 - (item.discountPercent / 100.0));
            } else if (item.discountAmount > 0 && !item.isComp) {
                lineTtc = Math.max(0, lineTtc - Number(item.discountAmount));
            }

            const isTakeaway = isTakeawayMode();
            const effectiveVatPercent = (isTakeaway && item.product.taxRateTakeawayPercent !== undefined && item.product.taxRateTakeawayPercent !== null)
                ? Number(item.product.taxRateTakeawayPercent)
                : Number(item.product.taxRatePercent || 10.0);

            centsByRate.set(effectiveVatPercent, (centsByRate.get(effectiveVatPercent) || 0) + lineCents(item));

            const courseClass = (item.course || 'Direct').toLowerCase();

            const row = document.createElement('div');
            row.className = `cart-item-row ${item.isDispatched ? 'dispatched' : 'pending'}`;
            row.innerHTML = `
                <div class="cart-item-info">
                    <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
                        <span class="cart-item-title">${escapeHtml(item.product.name)}</span>
                        ${item.isHappyHourApplied ? `<span class="cart-item-badge-hh" title="${t('order.hh_badge_title')}">🍻 [HH]</span>` : ''}
                        <span class="course-badge ${escapeHtml(courseClass)}" data-idx="${index}" title="${t('order.course_badge_title')}">${courseLabel(item.course || 'Direct')}</span>
                        ${seatMode ? `<button type="button" class="seat-badge" data-idx="${index}" title="${escapeHtml(t('order.change_seat_title'))}"${item.isDispatched ? ' disabled' : ''}>${escapeHtml(item.seatNumber == null ? t('order.seat_shared_short') : t('order.seat_short', { n: item.seatNumber }))}</button>` : ''}
                        ${item.isComp ? `<span class="comp-badge">${t('order.comp_badge')}</span>` : ''}
                        ${!item.isComp && item.discountPercent > 0 ? `<span class="comp-badge line-discount-badge">-${Number(item.discountPercent)}%</span>` : ''}${!item.isComp && item.discountAmount > 0 ? `<span class="comp-badge line-discount-badge">-${Number(item.discountAmount).toFixed(2)} €</span>` : ''}
                        ${item.isDispatched
                            ? `<span class="badge-dispatched" title="${t('order.dispatched_badge_title')}">${t('order.dispatched_badge')}</span>`
                            : item.lineId
                                ? `<span class="badge-pending" title="${t('order.pending_saved_title')}">${t('order.pending_saved_badge')}</span>`
                                : `<span class="badge-pending" title="${t('order.pending_new_title')}">${t('order.pending_new_badge')}</span>`}
                    </div>
                    <span class="cart-item-meta">${unitPrice.toFixed(2)} € × ${item.quantity} ${item.originalUnitPrice ? `<span style="text-decoration:line-through; color:var(--text-muted); margin-inline-start:4px;">(${Number(item.originalUnitPrice).toFixed(2)} €)</span>` : ''} ${item.modifiersPriceExtra ? `<span style="color:var(--success); font-weight:600;">${t('order.modifiers_extra_note', { amount: Number(item.modifiersPriceExtra).toFixed(2) })}</span>` : ''} ${t('order.cart_item_vat_suffix', { vat: effectiveVatPercent })}</span>
                    ${item.modifiers && item.modifiers.length > 0 ? `<div style="font-size:0.75rem;color:var(--accent);margin-top:2px;">↳ ${escapeHtml(item.modifiers.join(', '))}</div>` : ''}
                    ${cartAllergenLine(item)}
                    ${item.kitchenComment ? `<div style="font-size:0.72rem;color:var(--text-muted);font-style:italic;margin-top:1px;">💬 ${escapeHtml(item.kitchenComment)}</div>` : ''}
                </div>
                <div class="cart-item-controls">
                    <button class="btn-qty" data-action="minus" data-idx="${index}">-</button>
                    ${item.lineId && item.isDispatched && canVoidItems() ? `<button class="btn-qty" data-action="void" data-idx="${index}" title="${escapeHtml(t('line_void.action'))}" aria-label="${escapeHtml(t('line_void.action'))}">✕</button>` : ''}
                    <span style="font-weight:700;">${item.quantity}</span>
                    <button class="btn-qty" data-action="plus" data-idx="${index}">+</button>
                    <span class="cart-item-price" style="${item.isComp ? 'text-decoration:line-through;color:var(--text-muted);' : ''}">${lineTtc.toFixed(2)} €</span>
                </div>
            `;
            rows.push({ item, row });
        });
        appendCartRows(rows);

        // Comme le serveur : la remise de commande est répartie au prorata du TTC de chaque taux, puis HT = TTC / (1 + taux), TVA = TTC − HT.
        const totalCents = Math.round(calculateTotalTtc() * 100);
        const rates = [...centsByRate.keys()].sort((a, b) => a - b);
        const shares = allocateCents(totalCents, rates.map(r => centsByRate.get(r)));
        const htCents = shares.reduce((sum, share, i) => sum + Math.round(share / (1 + rates[i] / 100)), 0);
        elements.summaryHt.textContent = `${(htCents / 100).toFixed(2)} €`;
        elements.summaryVat.textContent = `${((totalCents - htCents) / 100).toFixed(2)} €`;
        renderDiscountSummary(totalCents);
        if (document.getElementById('summaryVatLabel')) {
            document.getElementById('summaryVatLabel').textContent = isTakeawayMode()
                ? t('order.vat_label')
                : t('order.vat_label_eatin');
        }
        elements.summaryTtc.textContent = `${calculateTotalTtc().toFixed(2)} €`; // même total que l'encaissement
        elements.cartBarTotal.textContent = elements.summaryTtc.textContent;
        // Table : la barre propose la cuisine tant qu'il reste à envoyer (ou ticket vide), puis l'encaissement.
        const toKitchen = !!state.activeTable && state.activeTable !== 'Comptoir'
            && (!state.cart.length || state.cart.some(i => !i.isDispatched));
        elements.btnCartBarKitchen.hidden = !toKitchen;
        elements.btnCartBarPay.hidden = toKitchen;
        elements.cartBarCount.textContent = t('order.cart_bar_count', { count: state.cart.reduce((n, item) => n + item.quantity, 0) });
        renderActionLabels();

        // Attach quantity buttons
        elements.cartItemsList.querySelectorAll('.btn-qty').forEach(btn => {
            btn.addEventListener('click', (e) => {
                const idx = parseInt(btn.getAttribute('data-idx'));
                const action = btn.getAttribute('data-action');
                const item = state.cart[idx];
                if (!item) return;
                if (action === 'plus') {
                    if (item.lineId) {
                        // Ligne déjà enregistrée : on ajoute un brouillon identique (fusionné côté serveur).
                        const draft = state.cart.find(i => !i.lineId && i.product.id === item.product.id && i.course === item.course
                            && (i.seatNumber ?? null) === (item.seatNumber ?? null)
                            && (i.modifiers || []).join('|') === (item.modifiers || []).join('|') && !i.kitchenComment
                            && (i.modifiersPriceExtra || 0) === (item.modifiersPriceExtra || 0) && i.product.price === item.product.price);
                        if (draft) {
                            draft.quantity += 1;
                        } else {
                            state.cart.push({ ...item, product: { ...item.product }, modifiers: [...(item.modifiers || [])], lineId: null, quantity: 1, isDispatched: false, isComp: false, discountPercent: 0, discountAmount: 0, kitchenComment: '' });
                        }
                    } else {
                        item.quantity += 1;
                    }
                } else if (action === 'void') {
                    openLineVoidModal(item);
                    return;
                } else if (action === 'minus') {
                    if (item.lineId && item.isDispatched) {
                        if (canVoidItems()) openLineVoidModal(item);
                        else showToast(t('order.item_locked_warning'), 'warning');
                        return;
                    }
                    if (item.lineId) {
                        // Ligne enregistrée non envoyée : correction côté serveur (sans motif), puis on relit la commande.
                        if (lineCorrectionsInFlight.has(item.lineId)) return; // double tap : une seule correction à la fois
                        lineCorrectionsInFlight.add(item.lineId);
                        // Sans réponse (réseau), la clé est gardée : le tap suivant rejoue la même correction au lieu d'en ajouter une.
                        const lineId = item.lineId;
                        const key = lineCorrectionKeys.get(lineId) ?? newIdempotencyKey();
                        lineCorrectionKeys.set(lineId, key);
                        voidOrderItem(state.activeOrderId, lineId, 1, '', key)
                            .then(answered => { if (answered !== null) lineCorrectionKeys.delete(lineId); })
                            .finally(() => lineCorrectionsInFlight.delete(lineId));
                        return;
                    }
                    item.quantity -= 1;
                    if (item.quantity <= 0) {
                        state.cart.splice(idx, 1);
                    }
                }
                renderCart();
            });
        });

        // Siège d'une ligne : vers le siège actif, ou le suivant si elle y est déjà.
        elements.cartItemsList.querySelectorAll('.seat-badge').forEach(badge => {
            badge.addEventListener('click', () => {
                const item = state.cart[parseInt(badge.getAttribute('data-idx'))];
                if (item) changeLineSeat(item);
            });
        });

        // Attach course cycling on course badge click
        elements.cartItemsList.querySelectorAll('.course-badge').forEach(badge => {
            badge.addEventListener('click', (e) => {
                const idx = parseInt(badge.getAttribute('data-idx'));
                if (state.cart[idx] && !state.cart[idx].lineId) {
                    state.cart[idx].course = cycleCourse(state.cart[idx].course || 'Direct');
                    renderCart();
                    showToast(t('order.course_changed_toast', { course: courseLabel(state.cart[idx].course) }), 'info');
                }
            });
        });
    }

    /** Portrait : le panier s'ouvre en tiroir au-dessus du catalogue. */
    function setCartDrawer(open) {
        if (elements.posView.classList.contains('cart-open') === open) return;
        elements.posView.classList.toggle('cart-open', open);
        elements.btnCartToggle.setAttribute('aria-expanded', String(open));
        const dialogAttrs = { role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': 'activeTableBadge' };
        for (const [name, value] of Object.entries(dialogAttrs)) {
            if (open) elements.cartPanel.setAttribute(name, value);
            else elements.cartPanel.removeAttribute(name);
        }
        (open ? elements.btnCartClose : elements.btnCartToggle).focus();
    }

    function canVoidItems() {
        return state.operator?.role === 'FloorManager' || state.operator?.role === 'Admin';
    }

    /** Clé d'idempotence (UUID v4) d'une intention de l'utilisateur. */
    function newIdempotencyKey() {
        if (crypto.randomUUID) return crypto.randomUUID();
        // randomUUID n'existe qu'en contexte sécurisé (HTTPS, localhost) ; le client est souvent servi en HTTP sur le réseau local.
        const b = crypto.getRandomValues(new Uint8Array(16));
        b[6] = (b[6] & 0x0f) | 0x40;
        b[8] = (b[8] & 0x3f) | 0x80;
        const h = [...b].map(x => x.toString(16).padStart(2, '0')).join('');
        return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
    }

    /**
     * Clé d'idempotence d'un encaissement : la même tant que la même demande repart sans réponse (réseau coupé),
     * oubliée dès qu'une réponse arrive (deux parts identiques d'un partage sont deux encaissements).
     */
    let paymentAttempt = null; // { body, key }
    function paymentKey(payload) {
        const body = JSON.stringify(payload);
        if (paymentAttempt?.body !== body) paymentAttempt = { body, key: newIdempotencyKey() };
        return paymentAttempt.key;
    }

    /** Même règle pour les autres écritures rejouables (ajout de lignes, facturation chambre, annulation de reçu) : une clé par nom d'intention. */
    const intentAttempts = new Map(); // nom -> { body, key }
    function intentKey(name, payload) {
        const body = JSON.stringify(payload);
        if (intentAttempts.get(name)?.body !== body) intentAttempts.set(name, { body, key: newIdempotencyKey() });
        return intentAttempts.get(name).key;
    }

    /**
     * Annule (ligne envoyée, motif obligatoire) ou corrige (ligne non envoyée) `quantity` unités ; relit la commande.
     * `key` : en-tête Idempotency-Key, le même pour toutes les tentatives d'une même intention.
     * Renvoie true (fait), false (refusé) ou null (pas de réponse : l'effet est inconnu, on garde la clé).
     */
    const lineCorrectionsInFlight = new Set();
    const lineCorrectionKeys = new Map();
    async function voidOrderItem(orderId, lineId, quantity, reason, key) {
        try {
            await ensureAuthToken();
            const res = await fetch(`/api/orders/${orderId}/items/${lineId}/void`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'Idempotency-Key': key },
                body: JSON.stringify({ quantity, reason })
            });
            if (!res.ok) {
                showToast(await readApiError(res, t('line_void.error')), 'error');
                return false;
            }
            await loadActiveTableOrder(state.activeTable);
            if (!state.cart.length) setCartDrawer(false);
            return true;
        } catch {
            showToast(t('line_void.error'), 'error');
            return null;
        }
    }

    let lineVoidTarget = null;
    let lineVoidAttempt = null; // { payload, key } : la même clé tant que l'utilisateur renvoie la même demande
    function openLineVoidModal(item) {
        lineVoidTarget = item;
        lineVoidAttempt = null;
        document.getElementById('lineVoidName').textContent = item.product.name;
        const qty = document.getElementById('inputLineVoidQty');
        qty.max = item.quantity;
        qty.value = 1;
        document.getElementById('inputLineVoidReason').value = '';
        document.getElementById('lineVoidModal').classList.add('active');
    }
    function closeLineVoidModal() {
        document.getElementById('lineVoidModal').classList.remove('active');
        lineVoidTarget = null;
    }
    document.getElementById('btnCloseLineVoidModal').addEventListener('click', closeLineVoidModal);
    document.getElementById('btnCancelLineVoid').addEventListener('click', closeLineVoidModal);
    document.getElementById('formLineVoid').addEventListener('submit', async (e) => {
        e.preventDefault();
        const item = lineVoidTarget;
        const reason = document.getElementById('inputLineVoidReason').value.trim();
        const quantity = parseInt(document.getElementById('inputLineVoidQty').value, 10);
        if (!item || !reason || !(quantity >= 1 && quantity <= item.quantity)) return;
        const submit = e.submitter || e.target.querySelector('[type=submit]');
        submit.disabled = true; // double tap : une seule annulation par envoi
        const payload = `${item.lineId}|${quantity}|${reason}`;
        if (lineVoidAttempt?.payload !== payload) lineVoidAttempt = { payload, key: newIdempotencyKey() };
        try {
            if (await voidOrderItem(state.activeOrderId, item.lineId, quantity, reason, lineVoidAttempt.key)) {
                showToast(t('line_void.done', { qty: quantity, name: item.product.name, reason }), 'success');
                closeLineVoidModal();
            }
        } finally {
            submit.disabled = false;
        }
    });

    let clearingCart = false;
    elements.btnClearCart.addEventListener('click', async () => {
        if (state.cart.length === 0 || clearingCart) return;

        // Brouillons retirés sur place ; lignes enregistrées non envoyées corrigées côté serveur (sans motif, comme « − ») ;
        // lignes envoyées en cuisine conservées : leur annulation demande un motif.
        const drafts = state.cart.filter(i => !i.lineId);
        const unsent = state.cart.filter(i => i.lineId && !i.isDispatched);
        const sentCount = state.cart.length - drafts.length - unsent.length;

        if (drafts.length === 0 && unsent.length === 0) {
            showToast(t('order.clear_locked_error'), 'error');
            return;
        }
        state.cart = state.cart.filter(i => i.lineId);
        let failed = false;
        if (unsent.length > 0) {
            clearingCart = true;
            try {
                await ensureAuthToken();
                for (const item of unsent) {
                    // Quantité entière : un nouvel essai sur une ligne déjà retirée renvoie 404, jamais un second retrait.
                    const res = await fetch(`/api/orders/${state.activeOrderId}/items/${item.lineId}/void`, {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json', 'Idempotency-Key': newIdempotencyKey() },
                        body: JSON.stringify({ quantity: item.quantity, reason: '' })
                    });
                    if (!res.ok) {
                        showToast(await readApiError(res, t('line_void.error')), 'error');
                        failed = true;
                        break;
                    }
                }
            } catch {
                showToast(t('line_void.error'), 'error');
                failed = true;
            } finally {
                clearingCart = false;
            }
            await loadActiveTableOrder(state.activeTable);
        }
        renderCart();
        if (failed) return;
        if (state.cart.length === 0) setCartDrawer(false);
        showToast(sentCount > 0 ? t('order.items_removed_toast', { count: drafts.length + unsent.length }) : t('order.cart_cleared_toast'), 'info');
    });

    // 1. Send to Kitchen
    elements.btnSendKitchen.addEventListener('click', async () => {
        if (state.cart.length === 0) {
            showToast(t('order.cart_empty_error'), 'error');
            return;
        }

        try {
            if (!(await saveActiveCartToServer())) return;

            const dispatchRes = await fetch(`/api/tables/${encodeURIComponent(state.activeTable)}/dispatch`, { method: 'POST' });
            if (!dispatchRes.ok) {
                showToast(t('order.kitchen_send_status_error', { status: dispatchRes.status }), 'error');
                return;
            }
            showToast(t('order.kitchen_sent_toast', { table: state.activeTable }), 'success');

            if (state.activeTable === 'Comptoir') {
                await loadActiveTableOrder('Comptoir');
            } else {
                state.cart = [];
                state.activeOrderId = null;
                renderCart();
                switchView('floorPlanView');
                await loadFloorPlanData();
            }
            
            await loadKdsData();
        } catch (err) {
            console.error('Erreur envoi cuisine:', err);
            showToast(t('order.kitchen_send_error'), 'error');
        }
    });

    // 2. Fire Suite (US3)
    if (elements.btnFireSuite) {
        elements.btnFireSuite.addEventListener('click', async () => {
            if (!state.activeTable) return;
            try {
                const res = await fetch(`/api/tables/${state.activeTable}/fire-suite`, { method: 'POST' });
                if (res.ok) {
                    showToast(t('order.fire_suite_toast', { table: state.activeTable }), 'success');
                    await loadKdsData();
                } else {
                    showToast(t('order.fire_suite_failed'), 'error');
                }
            } catch (err) {
                showToast(t('order.fire_suite_error'), 'error');
            }
        });
    }

    // ==================== MODALS & PAYMENTS ====================
    function setupModals() {
        // Modifiers & Extras Modal
        if (elements.btnCloseModifiersModal) {
            elements.btnCloseModifiersModal.addEventListener('click', () => {
                elements.modifiersModal.classList.remove('active');
                currentModifierProduct = null;
            });
        }
        if (elements.btnCancelModifiers) {
            elements.btnCancelModifiers.addEventListener('click', () => {
                elements.modifiersModal.classList.remove('active');
                currentModifierProduct = null;
            });
        }
        if (elements.btnConfirmModifiers) {
            elements.btnConfirmModifiers.addEventListener('click', () => {
                if (!currentModifierProduct) return;

                // Validate mandatory groups
                for (const group of (currentModifierProduct.modifierGroups || [])) {
                    if (group.isMandatory) {
                        const count = currentSelectedModifiers.filter(m => m.groupId === group.id).length;
                        if (count < (group.minSelections || 1)) {
                            showToast(t('order.modifier_min_warning', { min: group.minSelections || 1, group: group.groupName }), 'warning');
                            return;
                        }
                    }
                }

                const totalExtra = currentSelectedModifiers.reduce((sum, m) => sum + m.extraPrice, 0);
                const comment = elements.inputModifiersComment.value.trim();

                addToCart(
                    currentModifierProduct,
                    currentModifierCourse,
                    currentSelectedModifiers,
                    totalExtra,
                    comment
                );

                elements.modifiersModal.classList.remove('active');
                currentModifierProduct = null;
            });
        }

        // Transfer Modal (US1)
        elements.btnTransferModal.addEventListener('click', () => {
            elements.transferSourceTable.value = state.activeTable;
            elements.selectTargetTable.innerHTML = '';
            state.tables.forEach(t => {
                if (t.tableNumber !== state.activeTable) {
                    const opt = document.createElement('option');
                    opt.value = t.tableNumber;
                    opt.textContent = window.t('floor.table_option_label', { number: t.tableNumber, status: t.status === 0 || t.status === 'Free' ? window.t('floor.legend_free') : window.t('floor.table_option_status_merge') });
                    elements.selectTargetTable.appendChild(opt);
                }
            });
            elements.transferTableModal.classList.add('active');
        });

        document.getElementById('btnCloseTransferModal').addEventListener('click', () => {
            elements.transferTableModal.classList.remove('active');
        });
        document.getElementById('btnCancelTransfer').addEventListener('click', () => {
            elements.transferTableModal.classList.remove('active');
        });

        elements.formTransferTable.addEventListener('submit', async (e) => {
            e.preventDefault();
            const targetTable = elements.selectTargetTable.value;
            const mode = document.querySelector('input[name="transferMode"]:checked').value;
            const endpoint = mode === 'merge' ? `/api/tables/${state.activeTable}/merge` : `/api/tables/${state.activeTable}/transfer`;

            try {
                if (!(await saveActiveCartToServer())) return;
                await ensureAuthToken();
                const headers = { 'Content-Type': 'application/json' };
                if (state.token) headers['Authorization'] = `Bearer ${state.token}`;

                const res = await fetch(endpoint, {
                    method: 'POST',
                    headers: headers,
                    body: JSON.stringify({ targetTableNumber: targetTable })
                });
                const data = await res.json();
                if (res.ok && data.success) {
                    showToast(data.message || t('floor.table_transferred', { to: targetTable }), 'success');
                    elements.transferTableModal.classList.remove('active');
                    await loadFloorPlanData();
                    await loadActiveTableOrder(targetTable);
                } else {
                    showToast(data.message || t('floor.transfer_merge_error'), 'error');
                }
            } catch (err) {
                showToast(t('floor.transfer_network_error'), 'error');
            }
        });

        // Discount Modal (US2)
        elements.btnDiscountModal.addEventListener('click', async () => {
            if (state.cart.length > 0) {
                await saveActiveCartToServer();
            }
            elements.selectDiscountTarget.innerHTML = `<option value="global">${t('order.discount_target_global')}</option>`;
            state.cart.filter(item => item.lineId && !item.isComp).forEach(item => {
                const lineTotal = (Number(item.product.price) + Number(item.modifiersPriceExtra || 0)) * item.quantity;
                const params = { qty: item.quantity, name: item.product.name, total: lineTotal.toFixed(2) };
                for (const [kind, key] of [['pct', 'order.discount_target_line'], ['comp', 'order.discount_target_comp']]) {
                    const opt = document.createElement('option');
                    opt.value = `${kind}:${item.lineId}`;
                    opt.textContent = t(key, params);
                    elements.selectDiscountTarget.appendChild(opt);
                }
            });
            elements.selectDiscountTarget.dispatchEvent(new Event('change'));
            elements.discountModal.classList.add('active');
        });

        document.getElementById('btnCloseDiscountModal').addEventListener('click', () => {
            elements.discountModal.classList.remove('active');
        });
        document.getElementById('btnCancelDiscount').addEventListener('click', () => {
            elements.discountModal.classList.remove('active');
        });

        elements.selectDiscountTarget.addEventListener('change', () => {
            const target = elements.selectDiscountTarget.value;
            const isComp = target.startsWith('comp:');
            elements.groupDiscountType.style.display = isComp ? 'none' : 'flex';
            elements.groupDiscountValue.style.display = isComp ? 'none' : 'flex';
        });

        document.querySelectorAll('#groupDiscountType .btn-cap-quick').forEach(btn => {
            btn.addEventListener('click', () => {
                document.querySelectorAll('#groupDiscountType .btn-cap-quick').forEach(b => b.classList.remove('active'));
                btn.classList.add('active');
                elements.inputDiscountVal.value = btn.getAttribute('data-disc-val');
                elements.selectDiscountUnit.value = btn.getAttribute('data-disc-type') === 'Percent' ? 'Percentage' : 'FixedAmount';
            });
        });

        elements.selectDiscountReason.addEventListener('change', () => {
            elements.inputDiscountCustomReason.style.display = elements.selectDiscountReason.value === 'Autre motif' ? 'block' : 'none';
        });

        elements.btnResetDiscount.addEventListener('click', async () => {
            if (state.activeOrderId) {
                const target = elements.selectDiscountTarget.value;
                const res = target.startsWith('pct:')
                    ? await postLineDiscount(target.slice(4), 0, 0, '')
                    : await fetch(`/api/orders/${state.activeOrderId}/discount`, { method: 'DELETE' });
                if (res.ok) {
                    state.globalDiscount = null;
                    showToast(t('order.discount_removed_toast'), 'info');
                } else {
                    await showServerError(res, 'order.discount_apply_error');
                }
                elements.discountModal.classList.remove('active');
                await loadActiveTableOrder(state.activeTable);
            }
        });

        elements.formApplyDiscount.addEventListener('submit', async (e) => {
            e.preventDefault();
            if (state.cart.length > 0) {
                await saveActiveCartToServer();
            }
            if (!state.activeOrderId) {
                showToast(t('order.no_active_order_error'), 'error');
                return;
            }

            const target = elements.selectDiscountTarget.value;
            let reason = elements.selectDiscountReason.value;
            if (reason === 'Autre motif') {
                reason = elements.inputDiscountCustomReason.value.trim() || 'Remise accordée'; // nf525-texte-fixe : motif écrit dans le journal d'audit, jamais traduit
            }

            try {
                if (target === 'global') {
                    const unit = elements.selectDiscountUnit.value;
                    const type = unit === 'Percentage' ? 0 : 1;
                    const val = Math.round(parseFloat(elements.inputDiscountVal.value) * 100) / 100; // 2 décimales max : le serveur refuse au-delà

                    const res = await fetch(`/api/orders/${state.activeOrderId}/discount`, {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ type: type, value: val, reason: reason })
                    });
                    if (res.ok) {
                        showToast(t('order.discount_applied_toast', { val: val, unit: type === 0 ? '%' : '€' }), 'success');
                    } else {
                        await showServerError(res, 'order.discount_apply_error');
                    }
                } else if (target.startsWith('pct:')) {
                    const type = elements.selectDiscountUnit.value === 'Percentage' ? 0 : 1;
                    const val = Math.round(parseFloat(elements.inputDiscountVal.value) * 100) / 100;
                    const res = await postLineDiscount(target.slice(4), type, val, reason);
                    if (res.ok) {
                        showToast(t('order.discount_applied_toast', { val: val, unit: type === 0 ? '%' : '€' }), 'success');
                    } else {
                        await showServerError(res, 'order.discount_apply_error');
                    }
                } else {
                    const itemId = target.slice(5); // comp:<lineId>
                    const res = await fetch(`/api/orders/${state.activeOrderId}/items/${itemId}/comp`, {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ reason: reason })
                    });
                    if (res.ok) {
                        showToast(t('order.item_comped_toast'), 'success');
                    } else {
                        await showServerError(res, 'order.discount_apply_error');
                    }
                }
                elements.discountModal.classList.remove('active');
                await loadActiveTableOrder(state.activeTable);
            } catch (err) {
                showToast(t('order.discount_apply_error'), 'error');
            }
        });

        elements.btnCartToggle.addEventListener('click', () => setCartDrawer(true));
        elements.btnCartBarPay.addEventListener('click', () => elements.btnPayModal.click());
        elements.btnCartBarKitchen.addEventListener('click', () => elements.btnSendKitchen.click());
        document.querySelectorAll('#courseSelectorBar [data-course]').forEach(btn => {
            btn.addEventListener('click', () => {
                state.activeCourse = btn.dataset.course;
                renderCourseSelector();
            });
        });
        elements.cartScrim.addEventListener('click', () => setCartDrawer(false));
        let swipeStart = { x: 0, y: 0 };
        let dragged = false;
        elements.btnCartClose.addEventListener('pointerdown', (e) => {
            swipeStart = { x: e.clientX, y: e.clientY };
            dragged = false;
            elements.btnCartClose.setPointerCapture(e.pointerId); // la souris, contrairement au doigt, perd le bouton en glissant
        });
        elements.btnCartClose.addEventListener('pointerup', (e) => {
            const dy = e.clientY - swipeStart.y;
            dragged = Math.hypot(e.clientX - swipeStart.x, dy) > 10;
            if (dy > 80) setCartDrawer(false);
        });
        elements.btnCartClose.addEventListener('click', (e) => {
            // La capture fait suivre tout glissement d'un clic : on l'ignore. Au clavier (detail 0), on ferme toujours.
            if (!dragged || e.detail === 0) setCartDrawer(false);
        });
        document.addEventListener('keydown', (e) => {
            // Une fenêtre ouverte par-dessus garde la priorité.
            if (e.key === 'Escape' && !document.querySelector('.modal-overlay.active')) setCartDrawer(false);
        });
        window.matchMedia('(orientation: landscape) and (min-width: 900px)').addEventListener('change', () => setCartDrawer(false));

        // Payment Modal & Tips (US4)
        elements.btnPayModal.addEventListener('click', async () => {
            if (getAmountDue() <= 0) {
                showToast(t('order.amount_zero_error'), 'error');
                return;
            }
            if (!(await saveActiveCartToServer())) return;
            state.splitPlan = null;
            state.splitActivePart = null;
            state.selectedTipPercent = 0;
            state.customTipAmount = 0;
            updateTipCalculation();
            syncPaymentPrintRow();
            syncTipVisibility();
            elements.paymentModal.classList.add('active');
        });

        elements.btnClosePayModal.addEventListener('click', () => {
            elements.paymentModal.classList.remove('active');
        });

        elements.tipPills.forEach(pill => {
            pill.addEventListener('click', () => {
                elements.tipPills.forEach(p => p.classList.remove('active'));
                pill.classList.add('active');
                if (pill.id === 'btnTipCustom') {
                    elements.tipCustomInputRow.style.display = 'block';
                    elements.inputCustomTip.focus();
                } else {
                    elements.tipCustomInputRow.style.display = 'none';
                    state.selectedTipPercent = parseInt(pill.getAttribute('data-tip-percent'));
                    state.customTipAmount = 0;
                    updateTipCalculation();
                }
            });
        });

        elements.inputCustomTip.addEventListener('input', () => {
            state.customTipAmount = parseFloat(elements.inputCustomTip.value) || 0;
            updateTipCalculation();
        });

        document.querySelectorAll('.btn-cash-bill').forEach(btn => {
            btn.addEventListener('click', () => {
                const amount = parseFloat(btn.getAttribute('data-cash'));
                executePayment(0, amount);
            });
        });

        document.querySelectorAll('.btn-tender:not(.btn-tender-hotel)').forEach(btn => {
            btn.addEventListener('click', () => {
                const tenderName = btn.getAttribute('data-tender');
                let method = 1; // CreditCard
                if (tenderName === 'Cash') method = 0;
                else if (tenderName === 'MealVoucher') method = 2;

                const totalWithTip = getFinalPayTotal();
                executePayment(method, totalWithTip);
            });
        });

        // Hotel Room Charge PMS (US5)
        elements.btnOpenRoomChargeModal.addEventListener('click', async () => {
            elements.paymentModal.classList.remove('active');
            await loadHotelRooms();
            elements.roomChargeTotalAmount.textContent = `${getFinalPayTotal().toFixed(2)} €`;
            elements.roomChargeModal.classList.add('active');
        });

        document.getElementById('btnCloseRoomChargeModal').addEventListener('click', () => {
            elements.roomChargeModal.classList.remove('active');
        });
        document.getElementById('btnCancelRoomCharge').addEventListener('click', () => {
            elements.roomChargeModal.classList.remove('active');
        });

        elements.selectHotelRoom.addEventListener('change', () => {
            const roomNum = elements.selectHotelRoom.value;
            const room = state.hotelRooms.find(r => r.roomNumber === roomNum);
            if (room) {
                elements.roomGuestName.textContent = room.guestName;
                const avail = (room.maxCreditLimit - room.currentBalance).toFixed(2);
                elements.roomCreditAvailable.textContent = `${avail} €`;
            }
        });

        elements.formRoomCharge.addEventListener('submit', async (e) => {
            e.preventDefault();
            const roomNum = elements.selectHotelRoom.value;
            const room = state.hotelRooms.find(r => r.roomNumber === roomNum);
            if (!room) return;

            if (!(await saveActiveCartToServer())) return;
            const baseAmount = getAmountDue();
            const tipAmount = getTipAmount();
            const sigData = elements.signatureCanvas.toDataURL('image/png');

            try {
                const chargeBody = {
                    orderId: state.activeOrderId || '00000000-0000-0000-0000-000000000000',
                    tableNumber: state.activeTable,
                    roomNumber: roomNum,
                    guestName: room.guestName,
                    amount: baseAmount,
                    tipAmount: tipAmount,
                    signatureDataUrl: sigData,
                    notes: `Facturation chambre ${roomNum}` // nf525-texte-fixe : note stockée telle quelle côté serveur
                };
                const res = await fetch('/api/hotel/room-charge', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json', 'Idempotency-Key': intentKey('room-charge', chargeBody) },
                    body: JSON.stringify(chargeBody)
                });
                intentAttempts.delete('room-charge');

                const data = await res.json();
                if (res.ok && data.success) {
                    showToast(data.message || t('payment.room_charge_success_toast'), 'success');
                    elements.roomChargeModal.classList.remove('active');
                    state.cart = [];
                    state.activeOrderId = null;
                    renderCart();
                    setCartDrawer(false);
                    await loadFloorPlanData();
                } else {
                    showToast(data.message || t('payment.room_charge_failed_toast'), 'error');
                }
            } catch (err) {
                showToast(t('payment.room_charge_network_error'), 'error');
            }
        });

        // Paiement par article : sélection de lignes (quantité, « à n »), devis serveur, encaissement.
        const itemPayModal = document.getElementById('itemPayModal');
        const itemPayList = document.getElementById('itemPayList');
        let itemPayQuote = null;
        let itemPayQuoteSeq = 0;

        function itemPaySelection() {
            return [...itemPayList.querySelectorAll('.item-pay-row')]
                .filter(r => r.querySelector('.item-pay-check').checked)
                .map(r => ({
                    orderItemId: r.dataset.lineId,
                    quantity: Number(r.querySelector('.item-pay-qty').value),
                    sharedBy: Number(r.querySelector('.item-pay-shared').value)
                }));
        }

        async function refreshItemPayQuote() {
            const lines = itemPaySelection();
            const total = document.getElementById('itemPayTotal');
            itemPayQuote = null;
            const seq = ++itemPayQuoteSeq;
            const setPayable = ok => {
                document.getElementById('btnItemPayCash').disabled = !ok;
                document.getElementById('btnItemPayCard').disabled = !ok;
            };
            setPayable(false);
            if (lines.length === 0) { total.textContent = (0).toFixed(2); return; }
            const res = await fetch('/api/checkout/lines-quote', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'Authorization': `Bearer ${state.token}` },
                body: JSON.stringify({ orderId: state.activeOrderId, lines })
            });
            if (seq !== itemPayQuoteSeq) return; // un devis plus récent est en route
            if (!res.ok) {
                const err = await res.json().catch(() => ({}));
                showToast(err.message || err.Message || t('payment.pay_error_generic'), 'error');
                return;
            }
            const quote = await res.json();
            if (seq !== itemPayQuoteSeq) return;
            itemPayQuote = quote;
            total.textContent = Number(quote.amount).toFixed(2);
            setPayable(true);
        }

        function renderItemPayRows() {
            itemPayList.innerHTML = state.cart.filter(l => l.lineId).map(l => {
                const left = Math.max(0, Math.round((l.netAmount - l.paidAmount) * 100) / 100);
                const exhausted = left <= 0.001 && l.netAmount > 0;
                const qty = Array.from({ length: l.quantity }, (_, i) => `<option value="${i + 1}"${i + 1 === l.quantity ? ' selected' : ''}>${i + 1}</option>`).join('');
                const shared = Array.from({ length: 12 }, (_, i) => `<option value="${i + 1}">${i + 1}</option>`).join('');
                const note = exhausted ? t('payment.by_item.paid')
                    : (l.paidAmount > 0.001 ? t('payment.by_item.remaining', { amount: left.toFixed(2) }) : '');
                return `<div class="item-pay-row" data-line-id="${escapeHtml(l.lineId)}" data-seat="${l.seatNumber == null ? '' : Number(l.seatNumber)}" data-quantity="${Number(l.quantity)}"${exhausted || l.isComp ? ' data-closed="1"' : ''}>
                    <input type="checkbox" class="item-pay-check" aria-label="${escapeHtml(t('payment.by_item.pick'))}"${exhausted ? ' disabled' : ''}>
                    <span class="item-pay-name">${escapeHtml(l.product.name)}</span>
                    <select class="item-pay-qty" aria-label="${escapeHtml(t('payment.by_item.qty'))}"${exhausted ? ' disabled' : ''}>${qty}</select>
                    <span>${escapeHtml(t('payment.by_item.shared_by'))}</span>
                    <select class="item-pay-shared" aria-label="${escapeHtml(t('payment.by_item.shared_by'))}"${exhausted ? ' disabled' : ''}>${shared}</select>
                    <small class="item-pay-note">${escapeHtml(note)}</small>
                </div>`;
            }).join('');
            renderItemPaySeats();
            refreshItemPayQuote();
        }

        /** Lignes d'un siège encore à payer (ni épuisées ni offertes). */
        function itemPaySeatRows(seat) {
            return [...itemPayList.querySelectorAll(`.item-pay-row[data-seat="${seat}"]:not([data-closed])`)];
        }

        function seatRowsSelected(rows) {
            return rows.length > 0 && rows.every(r => r.querySelector('.item-pay-check').checked
                && Number(r.querySelector('.item-pay-qty').value) === Number(r.dataset.quantity)
                && Number(r.querySelector('.item-pay-shared').value) === 1);
        }

        /** Boutons « Siège N » : cochent pour chaque ligne du siège toute la quantité (le devis se limite au reste), re-toucher décoche. */
        function renderItemPaySeats() {
            const bar = document.getElementById('itemPaySeats');
            const seats = [...new Set(state.cart.filter(l => l.lineId && l.seatNumber != null).map(l => l.seatNumber))]
                .sort((a, b) => a - b)
                .filter(seat => itemPaySeatRows(seat).length > 0);
            bar.hidden = seats.length === 0;
            bar.innerHTML = seats.map(seat => {
                const on = seatRowsSelected(itemPaySeatRows(seat));
                return `<button type="button" class="btn-item-pay-seat${on ? ' active' : ''}" data-seat="${seat}" aria-pressed="${on}">${escapeHtml(t('payment.by_item.seat_n', { n: seat }))}</button>`;
            }).join('');
        }

        document.getElementById('itemPaySeats').addEventListener('click', e => {
            const btn = e.target.closest('.btn-item-pay-seat');
            if (!btn) return;
            const rows = itemPaySeatRows(btn.dataset.seat);
            const select = !seatRowsSelected(rows);
            rows.forEach(r => {
                r.querySelector('.item-pay-check').checked = select;
                if (select) {
                    r.querySelector('.item-pay-qty').value = r.dataset.quantity;
                    r.querySelector('.item-pay-shared').value = '1';
                }
            });
            renderItemPaySeats();
            refreshItemPayQuote();
        });

        async function payByItem(method) {
            if (!itemPayQuote) return;
            const amount = Number(itemPayQuote.amount);
            const payload = {
                orderId: state.activeOrderId,
                tableNumber: state.activeTable,
                operatorId: state.operator?.id || '00000000-0000-0000-0000-000000000000',
                tenders: [{ method, amount, tendered: amount, changeGiven: 0 }],
                lines: itemPaySelection(),
                tipAmount: 0,
                requestReceiptPrint: false
            };
            const res = await fetch('/api/checkout/pay', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'Authorization': `Bearer ${state.token}`, 'Idempotency-Key': paymentKey(payload) },
                body: JSON.stringify(payload)
            });
            if (!res.ok) {
                const err = await res.json().catch(() => ({}));
                showToast(err.message || err.Message || t('payment.pay_error_generic'), 'error');
                return;
            }
            paymentAttempt = null;
            const data = await res.json();
            showToast(t('payment.paid_toast', { receipt: data.receiptNumber || 'NF', change: '0.00' }), 'success');
            itemPayModal.classList.remove('active');
            if (data.remainingBalance > 0.001) {
                const o = await fetch(`/api/tables/${encodeURIComponent(state.activeTable)}/order`);
                if (o.ok) hydrateCartFromOrder(await o.json(), false);
                renderCart();
            } else {
                state.amountPaid = 0; state.cart = []; state.activeOrderId = null; state.activeTable = null;
                renderCart();
                await loadFloorPlanData();
                switchView('floorPlanView');
            }
        }

        document.getElementById('btnPayByItem').addEventListener('click', async () => {
            if (!(await saveActiveCartToServer())) return;
            await ensureAuthToken();
            const o = await fetch(`/api/tables/${encodeURIComponent(state.activeTable)}/order`);
            if (!o.ok) { showToast(t('payment.split_bill_empty_error'), 'error'); return; }
            hydrateCartFromOrder(await o.json(), false);
            renderItemPayRows();
            itemPayModal.classList.add('active');
        });
        document.getElementById('btnCloseItemPay').addEventListener('click', () => itemPayModal.classList.remove('active'));
        itemPayList.addEventListener('change', () => { renderItemPaySeats(); refreshItemPayQuote(); });
        document.getElementById('btnItemPayCash').addEventListener('click', () => payByItem(0));
        document.getElementById('btnItemPayCard').addEventListener('click', () => payByItem(1));

        // Split Bill Modal
        elements.btnSplitBill.addEventListener('click', async () => {
            if (getAmountDue() <= 0) {
                showToast(t('payment.split_bill_empty_error'), 'error');
                return;
            }
            if (!(await saveActiveCartToServer())) return;
            updateSplitPartitions();
            elements.splitBillModal.classList.add('active');
        });

        document.getElementById('btnCloseSplitModal').addEventListener('click', () => {
            elements.splitBillModal.classList.remove('active');
        });

        elements.btnSplitMinus.addEventListener('click', () => {
            if (state.splitGuests > 2) {
                state.splitGuests -= 1;
                updateSplitPartitions();
            }
        });

        elements.btnSplitPlus.addEventListener('click', () => {
            if (state.splitGuests < 10) {
                state.splitGuests += 1;
                updateSplitPartitions();
            }
        });

        elements.btnConfirmSplit.addEventListener('click', () => {
            elements.splitBillModal.classList.remove('active');
            // Parts figées au centime près : le reste de la division va aux premiers convives.
            state.splitPlan = { parts: splitIntoParts(getAmountDue(), state.splitGuests), index: 0 };
            showCurrentSplitPart();
        });

        // Edit Grid Slot Modal (US2 & US3)
        if (elements.btnCloseEditSlotModal) {
            elements.btnCloseEditSlotModal.addEventListener('click', () => {
                elements.editSlotModal.classList.remove('active');
            });
        }

        if (elements.formEditSlot) {
            elements.formEditSlot.addEventListener('submit', async (e) => {
                e.preventDefault();
                await saveSlotCustomizationFromModal();
            });
        }

        if (elements.btnUnassignSlot) {
            elements.btnUnassignSlot.addEventListener('click', async () => {
                const row = parseInt(elements.editSlotRow.value);
                const col = parseInt(elements.editSlotCol.value);
                if (state.activeAdminGridCategory) {
                    await unassignSlot(state.activeAdminGridCategory, row, col);
                    elements.editSlotModal.classList.remove('active');
                }
            });
        }
    }

    async function loadHotelRooms() {
        try {
            const res = await fetch('/api/hotel/rooms');
            state.hotelRooms = await res.json();
            elements.selectHotelRoom.innerHTML = '';
            state.hotelRooms.forEach(room => {
                const opt = document.createElement('option');
                opt.value = room.roomNumber;
                opt.textContent = t('payment.hotel_room_option', { room: room.roomNumber, guest: room.guestName });
                elements.selectHotelRoom.appendChild(opt);
            });
            if (state.hotelRooms.length > 0) {
                elements.selectHotelRoom.dispatchEvent(new Event('change'));
            }
        } catch (err) {
            console.error('Erreur chargement chambres:', err);
        }
    }

    /** Pourboire calculé une seule fois en centimes : montant encaissé et pourboire envoyés en dérivent (affiché = envoyé). */
    function getTipCents() {
        if (state.customTipAmount > 0) return Math.round(state.customTipAmount * 100);
        return Math.round(Math.round(getAmountDue() * 100) * state.selectedTipPercent / 100);
    }

    function getTipAmount() {
        return getTipCents() / 100;
    }

    function getFinalPayTotal() {
        return (Math.round(getAmountDue() * 100) + getTipCents()) / 100;
    }

    function updateTipCalculation() {
        if (state.splitPlan) {
            showCurrentSplitPart();
            return;
        }
        const total = getAmountDue();
        const tip = getTipAmount();
        const finalTotal = getFinalPayTotal();

        elements.payRemainingAmount.innerHTML = `<bdi dir="ltr">${total.toFixed(2)} €</bdi>`;
        const alreadyPaid = document.getElementById('payAlreadyPaid');
        if (alreadyPaid) {
            alreadyPaid.style.display = state.amountPaid > 0 ? '' : 'none';
            alreadyPaid.textContent = t('payment.already_paid', { amount: Number(state.amountPaid || 0).toFixed(2) });
        }
        elements.payTotalWithTip.textContent = t('payment.total_with_tip_value', { total: finalTotal.toFixed(2), tip: tip.toFixed(2) });
    }

    function setupSignatureCanvas() {
        const canvas = elements.signatureCanvas;
        if (!canvas) return;
        const ctx = canvas.getContext('2d');
        let isDrawing = false;

        ctx.strokeStyle = '#1e1b17';
        ctx.lineWidth = 2.5;
        ctx.lineCap = 'round';

        function getPos(e) {
            const rect = canvas.getBoundingClientRect();
            const clientX = e.touches ? e.touches[0].clientX : e.clientX;
            const clientY = e.touches ? e.touches[0].clientY : e.clientY;
            return {
                x: clientX - rect.left,
                y: clientY - rect.top
            };
        }

        function start(e) {
            isDrawing = true;
            const pos = getPos(e);
            ctx.beginPath();
            ctx.moveTo(pos.x, pos.y);
            e.preventDefault();
        }

        function move(e) {
            if (!isDrawing) return;
            const pos = getPos(e);
            ctx.lineTo(pos.x, pos.y);
            ctx.stroke();
            e.preventDefault();
        }

        function stop() {
            isDrawing = false;
        }

        canvas.addEventListener('mousedown', start);
        canvas.addEventListener('mousemove', move);
        canvas.addEventListener('mouseup', stop);
        canvas.addEventListener('touchstart', start, { passive: false });
        canvas.addEventListener('touchmove', move, { passive: false });
        canvas.addEventListener('touchend', stop);

        elements.btnClearSignature.addEventListener('click', () => {
            ctx.clearRect(0, 0, canvas.width, canvas.height);
        });
    }

    /** Remise en pourcentage arrondie au centime (moitié vers le haut), comme `Math.Round(..., AwayFromZero)` du serveur. */
    function discountedCents(cents, percent) {
        return Math.floor((cents * (10000 - Math.round(percent * 100)) + 5000) / 10000);
    }

    /** TTC d'une ligne en centimes, remise de ligne comprise (0 si offerte). */
    function postLineDiscount(lineId, type, value, reason) {
        return fetch(`/api/orders/${state.activeOrderId}/items/${lineId}/discount`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ type, value, reason, percent: type === 0 ? value : undefined })
        });
    }

    function lineCents(item) {
        if (item.isComp) return 0;
        const unitCents = Math.round(Number(item.product.price || 0) * 100) + Math.round(Number(item.modifiersPriceExtra || 0) * 100);
        const line = unitCents * item.quantity;
        if (item.discountAmount > 0) return Math.max(0, line - Math.round(Number(item.discountAmount) * 100));
        return item.discountPercent > 0 ? Math.max(0, discountedCents(line, item.discountPercent)) : line;
    }

    /** Répartit `total` (centimes) au prorata de `weights` : plus fort reste, somme exacte. Miroir de `TaxAllocation.Allocate` (.NET) et `OrderMath.allocate` (iPad). */
    function allocateCents(total, weights) {
        const sum = weights.reduce((a, b) => a + b, 0);
        if (total <= 0 || sum <= 0) return weights.map(() => 0);
        if (total >= sum) return weights.slice();
        const shares = weights.map(w => Math.floor(total * w / sum));
        const order = weights.map((w, i) => ({ i, rem: (total * w) % sum })).sort((a, b) => b.rem - a.rem || a.i - b.i);
        for (const { i } of order.slice(0, total - shares.reduce((a, b) => a + b, 0))) shares[i] += 1;
        return shares;
    }

    /** Lignes « Sous-total » et « Remise » du ticket quand une remise de commande est active (comme l'iPad). */
    function renderDiscountSummary(totalCents) {
        const discount = state.globalDiscount;
        const subtotalCents = state.cart.reduce((sum, item) => sum + lineCents(item), 0);
        document.getElementById('summarySubtotalRow').hidden = !discount;
        document.getElementById('summaryDiscountRow').hidden = !discount;
        if (!discount) return;
        const isComp = discount.type === 2 || discount.type === 'Comp';
        const isPercent = discount.type === 0 || discount.type === 'Percentage';
        const label = isComp ? t('order.comp_badge') : isPercent ? `-${discount.value}%` : `-${Number(discount.value).toFixed(2)} €`;
        document.getElementById('summarySubtotal').textContent = `${(subtotalCents / 100).toFixed(2)} €`;
        document.getElementById('summaryDiscountLabel').textContent = t('order.discount_row_label', { label }) + (discount.reason ? ` · ${discount.reason}` : '');
        document.getElementById('summaryDiscount').textContent = `−${((subtotalCents - totalCents) / 100).toFixed(2)} €`;
    }

    /** Total TTC calculé en centimes entiers avec les arrondis du serveur (par ligne, puis remise de commande). */
    function calculateTotalTtc() {
        let cents = state.cart.reduce((sum, item) => sum + lineCents(item), 0);

        if (state.globalDiscount) {
            if (state.globalDiscount.type === 2 || state.globalDiscount.type === 'Comp') {
                cents = 0;
            } else if (state.globalDiscount.type === 0 || state.globalDiscount.type === 'Percentage') {
                cents = Math.max(0, discountedCents(cents, state.globalDiscount.value));
            } else if (state.globalDiscount.type === 1 || state.globalDiscount.type === 'FixedAmount') {
                cents = Math.max(0, cents - Math.round(state.globalDiscount.value * 100));
            }
        }
        return cents / 100;
    }

    /** Montant restant dû : tient compte des paiements partiels déjà encaissés (split). */
    function getAmountDue() {
        const total = calculateTotalTtc();
        return Math.max(0, Math.round((total - (state.amountPaid || 0)) * 100) / 100);
    }

    function splitIntoParts(amount, guests) {
        const totalCents = Math.round(amount * 100);
        const base = Math.floor(totalCents / guests);
        const remainder = totalCents % guests;
        return Array.from({ length: guests }, (_, i) => base + (i < remainder ? 1 : 0));
    }

    function showCurrentSplitPart() {
        const plan = state.splitPlan;
        if (!plan) return;
        state.splitActivePart = plan.parts[plan.index] / 100;
        state.selectedTipPercent = 0;
        state.customTipAmount = 0;
        // Seul le montant est isolé en LTR : la phrase suit la direction de la page (RTL en arabe).
        elements.payRemainingAmount.innerHTML = t('payment.split_part_amount', { amount: `<bdi dir="ltr">${state.splitActivePart.toFixed(2)} €</bdi>`, index: plan.index + 1, total: plan.parts.length });
        elements.payTotalWithTip.textContent = `${state.splitActivePart.toFixed(2)} €`;
        syncPaymentPrintRow();
        syncTipVisibility();
        elements.paymentModal.classList.add('active');
    }

    function updateSplitPartitions() {
        elements.splitGuestsCount.textContent = t('payment.split_guests_count', { count: state.splitGuests });
        elements.splitPartitionsList.innerHTML = '';
        const totalCents = Math.round(getAmountDue() * 100);
        const base = Math.floor(totalCents / state.splitGuests);
        let remainder = totalCents % state.splitGuests;

        for (let i = 1; i <= state.splitGuests; i++) {
            const cents = base + (remainder > 0 ? 1 : 0);
            if (remainder > 0) remainder--;
            const row = document.createElement('div');
            row.className = 'partition-row';
            row.innerHTML = `<span>${t('payment.split_guest_label', { n: i })}</span> <strong>${(cents / 100).toFixed(2)} €</strong>`;
            elements.splitPartitionsList.appendChild(row);
        }
    }

    /** Case « ticket de caisse » : réservée au paiement à table (le comptoir a sa propre case). */
    function syncPaymentPrintRow() {
        const row = document.getElementById('paymentPrintReceiptRow');
        if (row) row.style.display = state.activeTable === 'Comptoir' ? 'none' : '';
    }

    /** Pas de pourboire en partage : le serveur ne l'accepte que sur le paiement qui solde. */
    function syncTipVisibility() {
        const section = elements.tipPills[0]?.closest('.tip-section');
        if (section) section.style.display = state.splitPlan ? 'none' : '';
        if (state.splitPlan) {
            elements.inputCustomTip.value = '';
            elements.tipCustomInputRow.style.display = 'none';
            elements.tipPills.forEach((p, i) => p.classList.toggle('active', i === 0));
        }
    }

    function warnIfNotQueued(resData) {
        if (resData && resData.printQueued === false) showToast(t('payment.print_not_queued'), 'warning');
    }

    async function executePayment(tenderMethod, tendered) {
        if (state.activeTable === 'Comptoir') {
            await executeCounterCheckout(tenderMethod, tendered);
            return;
        }

        if (!(await saveActiveCartToServer())) return;
        const isSplit = (typeof state.splitActivePart === 'number' && state.splitActivePart > 0);
        const total = Math.round((isSplit ? state.splitActivePart : getFinalPayTotal()) * 100) / 100;
        if (tenderMethod === 0 && tendered + 0.001 < total) {
            showToast(t('payment.insufficient_tendered', { tendered: tendered.toFixed(2), total: total.toFixed(2) }), 'warning');
            return;
        }
        // Hors espèces, le montant remis est exactement le montant encaissé (pas de rendu).
        if (tenderMethod !== 0) tendered = total;
        const change = Math.max(0, Math.round((tendered - total) * 100) / 100);

        try {
            await ensureAuthToken();
            const headers = { 'Content-Type': 'application/json' };
            if (state.token) {
                headers['Authorization'] = `Bearer ${state.token}`;
            }

            const payload = {
                orderId: state.activeOrderId || '00000000-0000-0000-0000-000000000000',
                tableNumber: state.activeTable,
                operatorId: state.operator?.id || '00000000-0000-0000-0000-000000000000',
                tenders: [
                    {
                        method: tenderMethod,
                        amount: total,
                        tendered: tendered,
                        changeGiven: change
                    }
                ],
                tipAmount: isSplit ? 0 : Math.round(getTipAmount() * 100) / 100,
                requestReceiptPrint: document.getElementById('paymentPrintReceipt')?.checked === true
            };

            headers['Idempotency-Key'] = paymentKey(payload);
            const res = await fetch('/api/checkout/pay', {
                method: 'POST',
                headers: headers,
                body: JSON.stringify(payload)
            });

            if (res.ok) {
                const resData = await res.json();
                paymentAttempt = null;
                if (payload.requestReceiptPrint && !(resData.remainingBalance > 0.001)) warnIfNotQueued(resData);
                const printBox = document.getElementById('paymentPrintReceipt');
                if (printBox) printBox.checked = false;
                showToast(t('payment.paid_toast', { receipt: resData.receiptNumber || 'NF', change: change.toFixed(2) }), 'success');
                elements.paymentModal.classList.remove('active');

                if (resData.remainingBalance > 0.001) {
                    state.amountPaid = (state.amountPaid || 0) + Number(resData.totalPaid ?? total);
                    showToast(t('payment.remaining_balance_toast', { balance: resData.remainingBalance.toFixed(2) }), 'info');
                    const plan = state.splitPlan;
                    if (plan && plan.index + 1 < plan.parts.length) {
                        // Part suivante du partage.
                        plan.index += 1;
                        showCurrentSplitPart();
                    } else {
                        // Solde restant (arrondis, paiement partiel libre) : encaissement classique.
                        state.splitPlan = null;
                        state.splitActivePart = null;
                        syncTipVisibility();
                        renderCart();
                    }
                } else {
                    state.splitActivePart = null;
                    state.splitPlan = null;
                    state.amountPaid = 0;
                    state.cart = [];
                    state.activeOrderId = null;
                    state.activeTable = null;
                    renderCart();
                    await loadFloorPlanData();
                    switchView('floorPlanView');
                }
            } else {
                paymentAttempt = null;
                let errMsg = t('payment.pay_error_generic');
                try {
                    const errData = await res.json();
                    if (errData && errData.message) errMsg = errData.message;
                } catch (_) { }
                showToast(errMsg, 'error');
            }
        } catch (err) {
            console.error('Erreur paiement:', err);
            showToast(t('payment.pay_error_catch'), 'error');
        }
    }

    // ==================== TAKEAWAY & DIRECT SALES (FEATURE 018) ====================
    async function openDirectCounterOrder(destination = 'Takeaway') {
        const wasCounter = state.activeTable === 'Comptoir';
        if (state.activeTable && !wasCounter) {
            await saveActiveCartToServer();
            state.cart = [];
        }
        state.activeTable = 'Comptoir';
        state.destination = destination;

        if (elements.activeTableBadge) {
            elements.activeTableBadge.textContent = 'Comptoir';
        }

        updateDestinationToggleUI();

        try {
            await ensureAuthToken();
            const destEnum = destinationToEnum(destination);
            const res = await fetch('/api/orders/counter/direct', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    terminalId: state.terminalId || 'POS_A',
                    destination: destEnum
                })
            });

            if (res.ok) {
                const orderData = await res.json();
                state.activeCovers = 1;
                state.pickupNumber = orderData.pickupNumber || null;
                state.pickupBuzzer = orderData.pickupBuzzer || null;
                state.amountPaid = 0;
                state.splitPlan = null;
                // Une commande comptoir déjà entamée garde sa destination ; sinon on applique celle choisie.
                if ((orderData.lines || []).length > 0) {
                    state.destination = destinationFromEnum(orderData.destination);
                    updateDestinationToggleUI();
                } else if (orderData.destination !== destEnum) {
                    const switched = await fetch(`/api/orders/${orderData.orderId}/destination`, {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ destination: destEnum })
                    });
                    if (!switched.ok) {
                        state.destination = destinationFromEnum(orderData.destination);
                        updateDestinationToggleUI();
                        await showServerError(switched, 'order.discount_apply_error');
                    }
                }
                hydrateCartFromOrder(orderData, wasCounter);
                renderCart();
            }
        } catch (err) {
            console.error('Erreur openDirectCounterOrder:', err);
        }
    }

    function updateDestinationToggleUI() {
        const isTakeaway = isTakeawayMode();
        if (elements.btnDestTakeaway && elements.btnDestEatIn) {
            elements.btnDestTakeaway.classList.toggle('active', isTakeaway);
            elements.btnDestEatIn.classList.toggle('active', !isTakeaway);
        }
        if (elements.activeCoversBadge) {
            elements.activeCoversBadge.style.display = 'none';
        }
    }

    async function switchDestination(newDest) {
        const previousDest = state.destination;
        state.destination = newDest;
        updateDestinationToggleUI();

        // Aucune commande comptoir chargée : on l'ouvre d'abord pour pouvoir y enregistrer la destination.
        if (!state.activeOrderId && state.activeTable === 'Comptoir') {
            await openDirectCounterOrder(newDest);
        }

        if (state.activeOrderId) {
            try {
                await ensureAuthToken();
                const destEnum = destinationToEnum(newDest);
                const res = await fetch(`/api/orders/${state.activeOrderId}/destination`, {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ destination: destEnum })
                });
                if (!res.ok) {
                    state.destination = previousDest;
                    updateDestinationToggleUI();
                    renderCart();
                    await showServerError(res, 'order.discount_apply_error');
                    return;
                }
            } catch (err) {
                console.warn('Erreur switchDestination API:', err);
            }
        }

        renderCart();
        showToast(t('order.destination_switched_toast', { mode: newDest === 'Takeaway' ? t('order.destination_takeaway_label') : t('order.destination_eatin_label') }), 'info');
    }

    async function updateHeldQueueCount() {
        try {
            await ensureAuthToken();
            const res = await fetch(`/api/orders/counter/held?terminalId=${encodeURIComponent(state.terminalId || 'POS_A')}`);
            if (res.ok) {
                const list = await res.json();
                state.heldOrders = list;
                if (elements.heldBadgeCount) {
                    elements.heldBadgeCount.textContent = list.length;
                }
            }
        } catch (err) {
            console.warn('Erreur updateHeldQueueCount:', err);
        }
    }

    async function holdCurrentCart() {
        if (state.cart.length === 0) {
            showToast(t('order.hold_cart_empty_warning'), 'warning');
            return;
        }

        // Nom proposé : premier « Client #N » pas encore utilisé (même règle que l'app iPad).
        const usedLabels = new Set(state.heldOrders.map(h => h.customerLabel));
        let number = 1;
        while (usedLabels.has(t('order.hold_customer_label', { n: number }))) number++;
        const suggested = t('order.hold_customer_label', { n: number });

        const input = prompt(t('order.hold_prompt'), suggested);
        if (input === null) return; // Annuler : le panier reste en cours
        const label = input.trim() || suggested;

        await saveActiveCartToServer();

        try {
            await ensureAuthToken();
            const res = await fetch('/api/orders/counter/hold', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    orderId: state.activeOrderId,
                    terminalId: state.terminalId || 'POS_A',
                    customerLabel: label
                })
            });

            if (res.ok) {
                showToast(t('order.hold_success_toast', { label: label }), 'success');
                state.cart = [];
                state.activeOrderId = null;
                setCartDrawer(false);
                await updateHeldQueueCount();
                await openDirectCounterOrder(state.destination);
            } else {
                const errData = await res.json().catch(() => ({}));
                showToast(errData.message || t('order.hold_error_generic'), 'error');
            }
        } catch (err) {
            showToast(t('order.hold_network_error'), 'error');
        }
    }

    async function renderHeldOrdersModal() {
        await updateHeldQueueCount();
        if (!elements.heldOrdersList) return;
        elements.heldOrdersList.innerHTML = '';

        if (state.heldOrders.length === 0) {
            elements.heldOrdersList.innerHTML = `
                <div style="text-align:center; padding:30px; color:var(--text-muted);">
                    <div style="font-size:2.5rem; margin-bottom:8px;">⏸️</div>
                    <strong>${t('order.held_list_empty_title')}</strong>
                    <div style="font-size:0.85rem; margin-top:4px;">${t('order.held_list_empty_hint')}</div>
                </div>
            `;
            elements.heldOrdersModal.classList.add('active');
            return;
        }

        state.heldOrders.forEach(h => {
            const card = document.createElement('div');
            card.className = 'held-order-card';
            const heldTime = new Date(h.heldAtUtc).toLocaleTimeString(window.i18n.locale, { hour: '2-digit', minute: '2-digit' });
            const holdId = h.id || h.holdId;
            let totalAmount = 0;
            if (typeof h.totalTtc === 'object' && h.totalTtc !== null) {
                totalAmount = h.totalTtc.amountInCents !== undefined ? (h.totalTtc.amountInCents / 100) : Number(h.totalTtc.amount || 0);
            } else {
                totalAmount = Number(h.totalTtc || 0);
            }
            card.innerHTML = `
                <div>
                    <div style="font-weight:700; font-size:1rem; color:var(--text-main);">${h.customerLabel ? escapeHtml(h.customerLabel) : t('order.held_card_default_name')}</div>
                    <div style="font-size:0.8rem; color:var(--text-muted); margin-top:2px;">
                        ${t('order.held_card_meta', { count: h.itemCount, amount: totalAmount.toFixed(2), time: heldTime })}
                    </div>
                </div>
                <div class="held-card-actions">
                    <button type="button" class="btn-action btn-pay btn-recall-held" data-id="${escapeHtml(holdId)}" style="padding:8px 14px; font-size:0.85rem;">
                        ${t('order.held_recall_btn')}
                    </button>
                    <button type="button" class="btn-secondary btn-void-held" data-id="${escapeHtml(holdId)}" style="padding:8px 12px; font-size:0.85rem; color:var(--danger); border-color:rgba(212,70,42,0.3);">
                        ${t('order.held_void_btn')}
                    </button>
                </div>
            `;

            card.querySelector('.btn-recall-held').addEventListener('click', async () => {
                await recallHeldOrder(holdId);
            });

            card.querySelector('.btn-void-held').addEventListener('click', () => {
                state.pendingVoidHoldId = holdId;
                state.supervisorPinInput = '';
                elements.supervisorPinInput.value = '';
                elements.heldOrdersModal.classList.remove('active');
                elements.supervisorPinModal.classList.add('active');
            });

            elements.heldOrdersList.appendChild(card);
        });

        elements.heldOrdersModal.classList.add('active');
    }

    async function recallHeldOrder(holdId) {
        try {
            await ensureAuthToken();
            const res = await fetch(`/api/orders/counter/held/${holdId}/recall`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' }
            });

            if (res.ok) {
                const orderData = await res.json();
                state.activeTable = 'Comptoir';
                state.destination = destinationFromEnum(orderData.destination);
                state.amountPaid = 0;
                state.splitPlan = null;
                updateDestinationToggleUI();
                hydrateCartFromOrder(orderData, false);

                elements.heldOrdersModal.classList.remove('active');
                renderCart();
                await updateHeldQueueCount();
                showToast(t('order.recall_success_toast'), 'success');
            } else {
                showToast(t('order.recall_failed_toast'), 'error');
            }
        } catch (err) {
            showToast(t('order.recall_error_toast'), 'error');
        }
    }

    async function verifySupervisorPinAndVoid() {
        if (!state.pendingVoidHoldId) return;
        const pin = state.supervisorPinInput;
        if (!pin) {
            showToast(t('order.supervisor_pin_required'), 'warning');
            return;
        }

        try {
            await ensureAuthToken();
            const res = await fetch(`/api/orders/counter/held/${state.pendingVoidHoldId}/void`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    supervisorPin: pin,
                    voidReason: 'Annulation au comptoir', // nf525-texte-fixe : motif écrit dans le journal d'audit, jamais traduit
                    terminalId: state.terminalId || 'POS_A'
                })
            });

            if (res.ok) {
                showToast(t('order.void_success_toast'), 'success');
                elements.supervisorPinModal.classList.remove('active');
                state.pendingVoidHoldId = null;
                state.supervisorPinInput = '';
                await updateHeldQueueCount();
            } else {
                const data = await res.json().catch(() => ({}));
                showToast(data.message || t('order.pin_invalid_toast'), 'error');
                state.supervisorPinInput = '';
                elements.supervisorPinInput.value = '';
            }
        } catch (err) {
            showToast(t('order.void_error_toast'), 'error');
        }
    }

    async function executeCounterCheckout(tenderMethod, tenderedAmount, facialValue = null, requestFiscalPrint = false) {
        if (state.cart.length === 0) {
            showToast(t('payment.cart_empty_warning'), 'warning');
            return;
        }

        await saveActiveCartToServer();

        const total = getFinalPayTotal();
        const policy = parseInt(elements.selectMealVoucherPolicy ? elements.selectMealVoucherPolicy.value : '0') || 0;
        const buzzer = elements.inputPickupBuzzer ? elements.inputPickupBuzzer.value.trim() : null;

        const payload = {
            orderId: state.activeOrderId,
            destination: destinationToEnum(state.destination),
            pickupBuzzer: buzzer || null,
            pickupScheduledAtUtc: null,
            tipAmount: getTipAmount(),
            requestFiscalReceiptPrint: requestFiscalPrint || (elements.chkPrintFiscalReceipt && elements.chkPrintFiscalReceipt.checked),
            mealVoucherPolicy: policy,
            tenders: [
                {
                    method: tenderMethod,
                    amount: Math.min(tenderedAmount, total),
                    tendered: tenderedAmount,
                    facialValue: facialValue || (tenderMethod === 2 ? tenderedAmount : null)
                }
            ]
        };

        try {
            await ensureAuthToken();
            const res = await fetch('/api/orders/counter/checkout', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'Idempotency-Key': paymentKey(payload) },
                body: JSON.stringify(payload)
            });

            const data = await res.json();
            paymentAttempt = null;
            if (res.ok) {
                warnIfNotQueued(data);
                // Success: Close payment modal
                if (elements.paymentModal) elements.paymentModal.classList.remove('active');

                // Fill Change Overlay
                elements.changeOverlayAmount.textContent = `${Number(data.changeGiven || 0).toFixed(2)} €`;
                elements.changeOverlayDetails.textContent = t('payment.change_details', { tendered: tenderedAmount.toFixed(2), total: Number(data.totalPaid || 0).toFixed(2) });
                elements.changeOverlayPickupNumber.textContent = data.pickupNumber || '#A-01';

                if (buzzer) {
                    elements.changeOverlayBuzzer.style.display = 'block';
                    elements.changeOverlayBuzzerVal.textContent = buzzer;
                } else {
                    elements.changeOverlayBuzzer.style.display = 'none';
                }

                if (data.issuedCreditVoucher) {
                    elements.changeOverlayCreditVoucherBox.style.display = 'block';
                    elements.changeOverlayCreditVoucherCode.textContent = data.issuedCreditVoucher.voucherCode;
                    elements.changeOverlayCreditVoucherAmount.textContent = t('payment.credit_voucher_amount', { amount: Number(data.issuedCreditVoucher.amount).toFixed(2) });
                } else {
                    elements.changeOverlayCreditVoucherBox.style.display = 'none';
                }

                // Show change overlay
                elements.changeOverlayModal.style.display = 'flex';
                elements.changeOverlayModal.classList.add('active');

                // Clear active cart & prepare for next sale
                state.cart = [];
                state.activeOrderId = null;
                renderCart();
                setCartDrawer(false);

                showToast(t('payment.sale_confirmed_toast', { pickup: data.pickupNumber, change: Number(data.changeGiven || 0).toFixed(2) }), 'success');
            } else {
                showToast(data.message || t('payment.checkout_error_generic'), 'error');
            }
        } catch (err) {
            console.error('Erreur executeCounterCheckout:', err);
            showToast(t('payment.checkout_network_error'), 'error');
        }
    }

    function setupTakeawayListeners() {
        // Destination toggle
        if (elements.btnDestTakeaway) {
            elements.btnDestTakeaway.addEventListener('click', () => switchDestination('Takeaway'));
        }
        if (elements.btnDestEatIn) {
            elements.btnDestEatIn.addEventListener('click', () => switchDestination('EatIn'));
        }

        // Held queue badge and modal
        if (elements.btnHeldQueue) {
            elements.btnHeldQueue.addEventListener('click', () => renderHeldOrdersModal());
        }
        if (elements.btnCloseHeldModal) {
            elements.btnCloseHeldModal.addEventListener('click', () => elements.heldOrdersModal.classList.remove('active'));
        }
        if (elements.btnHoldCart) {
            elements.btnHoldCart.addEventListener('click', () => holdCurrentCart());
        }

        // Supervisor PIN keypad
        document.querySelectorAll('.supervisor-pin-grid .btn-key').forEach(btn => {
            btn.addEventListener('click', () => {
                const key = btn.getAttribute('data-key');
                if (key === 'clear') {
                    state.supervisorPinInput = '';
                } else if (key === 'back') {
                    state.supervisorPinInput = state.supervisorPinInput.slice(0, -1);
                } else if (state.supervisorPinInput.length < 6) {
                    state.supervisorPinInput += key;
                }
                elements.supervisorPinInput.value = state.supervisorPinInput;
            });
        });

        if (elements.btnCancelSupervisorPin) {
            elements.btnCancelSupervisorPin.addEventListener('click', () => {
                elements.supervisorPinModal.classList.remove('active');
                state.pendingVoidHoldId = null;
                state.supervisorPinInput = '';
            });
        }

        if (elements.btnConfirmSupervisorPin) {
            elements.btnConfirmSupervisorPin.addEventListener('click', () => verifySupervisorPinAndVoid());
        }

        // Change overlay done button
        if (elements.btnChangeDone) {
            elements.btnChangeDone.addEventListener('click', async () => {
                elements.changeOverlayModal.style.display = 'none';
                elements.changeOverlayModal.classList.remove('active');
                await openDirectCounterOrder('Takeaway');
            });
        }

        // Fast Cash bar on cart
        if (elements.cartFastCashBar) {
            elements.cartFastCashBar.querySelectorAll('.btn-quick-cash').forEach(btn => {
                btn.addEventListener('click', async () => {
                    const cashVal = btn.getAttribute('data-cash');
                    const finalTotal = getFinalPayTotal();
                    if (finalTotal <= 0) {
                        showToast(t('payment.cart_empty_warning'), 'warning');
                        return;
                    }
                    const amount = cashVal === 'exact' ? finalTotal : parseFloat(cashVal);
                    if (amount < finalTotal && cashVal !== 'exact') {
                        showToast(t('payment.insufficient_amount_toast', { amount: amount.toFixed(2), total: finalTotal.toFixed(2) }), 'warning');
                        return;
                    }
                    await executeCounterCheckout(0, amount);
                });
            });
        }
    }

    // ==================== FLOOR PLAN ====================
    // ==================== PLAN DE SALLE : ÉTATS, PLAN DESSINÉ, VOLET ====================
    // États de service dérivés de la table et des bons de cuisine : libre, commande, cuisson, mange, retard, addition.
    const floorState = { tickets: [], reservations: [], mode: 'plan', sel: null };
    try { floorState.mode = localStorage.getItem('pos_floor_mode') === 'cards' ? 'cards' : 'plan'; } catch { /* stockage indisponible */ }

    function tableServiceState(table, tickets, now = Date.now()) {
        if (table.status === 0) return 'free';
        if (table.status === 2) return 'bill';
        if (table.status === 3) return 'paid';
        const open = tickets.filter(k => k.tableNumber === table.tableNumber && (k.status === 0 || k.status === 1));
        if (open.length) {
            const oldest = Math.min(...open.map(k => new Date(k.dispatchedAtUtc).getTime()));
            return now - oldest > KITCHEN_TARGET_MINUTES * 60000 ? 'late' : 'cooking';
        }
        return tickets.some(k => k.orderId && k.orderId === table.activeOrderId) ? 'eating' : 'ordering';
    }

    /** Forme et taille d'une table d'après sa capacité (le serveur ne stocke pas de dessin de salle). */
    function floorShape(table) {
        const seats = table.capacity || 2;
        if (String(table.tableNumber).toLowerCase() === 'bar') return { shape: 'bar', w: 270, h: 40, seats };
        if (seats <= 2) return { shape: 'round', w: 76, h: 76, seats };
        if (seats <= 4) return { shape: 'square', w: 96, h: 96, seats };
        if (seats <= 6) return { shape: 'rect', w: 170, h: 92, seats };
        return { shape: 'long', w: 230, h: 90, seats };
    }

    /** Disposition automatique en rangées sur un plan de 960 px de large. */
    function floorLayout(tables) {
        const out = {};
        let x = 70, y = 60, rowH = 0;
        tables.forEach(tb => {
            const s = floorShape(tb);
            if (x + s.w > 900) { x = 70; y += rowH + 70; rowH = 0; }
            out[tb.tableNumber] = { ...s, x, y };
            x += s.w + 64;
            rowH = Math.max(rowH, s.h);
        });
        return { boxes: out, height: y + rowH + 60 };
    }

    function floorChairs(b) {
        const out = [], g = 7, L = 26, T = 11;
        const top = n => { for (let i = 0; i < n; i++) out.push({ x: b.x + b.w * (i + .5) / n - L / 2, y: b.y - g - T, w: L, h: T }); };
        const bottom = n => { for (let i = 0; i < n; i++) out.push({ x: b.x + b.w * (i + .5) / n - L / 2, y: b.y + b.h + g, w: L, h: T }); };
        const left = n => { for (let i = 0; i < n; i++) out.push({ x: b.x - g - T, y: b.y + b.h * (i + .5) / n - L / 2, w: T, h: L }); };
        const right = n => { for (let i = 0; i < n; i++) out.push({ x: b.x + b.w + g, y: b.y + b.h * (i + .5) / n - L / 2, w: T, h: L }); };
        if (b.shape === 'bar') { for (let i = 0; i < b.seats; i++) out.push({ x: b.x + b.w * (i + .5) / b.seats - 11, y: b.y - 32, w: 22, h: 22 }); return out; }
        if (b.seats <= 2) { left(1); right(1); return out; }
        if (b.seats <= 4) { top(1); bottom(1); left(1); right(1); return out; }
        const side = Math.floor((b.seats - 2) / 2);
        top(side); bottom(b.seats - 2 - side); left(1); right(1);
        return out;
    }

    async function loadFloorPlanData() {
        try {
            const dayFrom = new Date(); dayFrom.setHours(0, 0, 0, 0);
            const dayTo = new Date(dayFrom); dayTo.setDate(dayTo.getDate() + 1);
            const [tables, tickets, reservations, takings] = await Promise.all([
                fetch('/api/tables').then(r => r.json()),
                fetchJsonOrEmpty('/api/kds/tickets'),
                fetchJsonOrEmpty(bkRangeUrl(bkDayString(new Date()))),
                // Réservé aux responsables : vide (tableau) pour les autres, la tuile n'apparaît alors pas.
                fetchJsonOrEmpty(`/api/dashboard/takings?from=${encodeURIComponent(dayFrom.toISOString())}&to=${encodeURIComponent(dayTo.toISOString())}&tzOffsetMinutes=${-new Date().getTimezoneOffset()}`)
            ]);
            floorState.takings = Array.isArray(takings) ? null : takings;
            state.tables = tables;
            floorState.tickets = tickets;
            floorState.reservations = reservations;
            state.heldByTable = {};
            const nowMs = Date.now();
            reservations
                .filter(r => !r.isWaitlist && r.status === 0 && r.tableNumber && new Date(r.startsAtUtc).getTime() + r.durationMinutes * 60000 > nowMs)
                .sort((a, b) => new Date(a.startsAtUtc) - new Date(b.startsAtUtc))
                .forEach(r => { state.heldByTable[r.tableNumber] ??= bkTime(r.startsAtUtc); });
            renderFloorPlan();
        } catch (err) {
            console.error('Erreur chargement plan de salle:', err);
        }
    }

    function floorStateLabel(s) { return t('floor.state_' + s); }

    function renderFloorStats() {
        const dining = state.tables.filter(tb => tb.tableNumber !== 'Comptoir');
        const states = dining.map(tb => tableServiceState(tb, floorState.tickets));
        const occupied = states.filter(s => s !== 'free').length;
        const guests = dining.reduce((s, tb) => s + (tb.status !== 0 ? (tb.coversCount || 0) : 0), 0);
        const waiting = states.filter(s => s === 'cooking' || s === 'late').length;
        const needs = needsState.items.length;
        const tile = (n, key, extra = '') => `<div class="floor-stat${extra}"><b>${n}</b><span>${escapeHtml(t(key))}</span></div>`;
        const tk = floorState.takings;
        const pct = tk && tk.compareByNowTtc > 0 ? Math.round((tk.totalTtc / tk.compareByNowTtc - 1) * 100) : null;
        const takingsTile = tk ? `<div class="floor-stat${pct != null && pct < 0 ? ' warn' : ''}"><b>${Number(tk.totalTtc).toFixed(2)} €</b><span>${escapeHtml(t('takings.tile_total'))}</span><small>${pct == null ? '' : escapeHtml(t('takings.vs_last_week', { pct: `${pct >= 0 ? '+' : '−'}${Math.abs(pct)}` }))}</small></div>` : '';
        document.getElementById('floorStats').innerHTML = takingsTile +
            tile(`${occupied}/${dining.length}`, 'floor.stat_tables') + tile(guests, 'floor.stat_guests') +
            tile(waiting, 'floor.stat_food', states.includes('late') ? ' warn' : '') + tile(needs, 'floor.stat_needs', needs ? ' warn' : '');
    }

    function renderFloorPlan() {
        document.querySelectorAll('[data-floor-mode]').forEach(b => b.setAttribute('aria-pressed', String(b.dataset.floorMode === floorState.mode)));
        document.getElementById('floorSplit').hidden = floorState.mode !== 'plan';
        document.getElementById('floorTablesGrid').hidden = floorState.mode !== 'cards';
        renderFloorStats();
        if (floorState.mode === 'plan') { renderFloorDrawing(); renderFloorPane(); } else { renderFloorCards(); }
    }

    function renderFloorDrawing() {
        const dining = state.tables.filter(tb => tb.tableNumber !== 'Comptoir');
        const { boxes, height } = floorLayout(dining);
        const css = (b) => `left:${b.x}px;top:${b.y}px;width:${b.w}px;height:${b.h}px`;
        let html = '';
        dining.forEach(tb => {
            const b = boxes[tb.tableNumber];
            const s = tableServiceState(tb, floorState.tickets);
            floorChairs(b).forEach((c, i) => { html += `<i class="floor-chair${i < (tb.status !== 0 ? tb.coversCount || 0 : 0) ? ' on' : ''}" style="${css(c)}"></i>`; });
            const held = s === 'free' ? state.heldByTable?.[tb.tableNumber] : null;
            const label = held ? t('bookings.held', { time: held }) : floorStateLabel(s);
            html += `<button type="button" class="floor-tbl ${b.shape} s-${s}${floorState.sel === tb.tableNumber ? ' sel' : ''}" data-table="${escapeHtml(tb.tableNumber)}" style="${css(b)}" aria-label="${escapeHtml(tb.tableNumber + ', ' + label)}"><b>${escapeHtml(tb.tableNumber)}</b><span>${escapeHtml(label)}</span></button>`;
        });
        const plan = document.getElementById('floorPlanDraw'), inner = document.getElementById('floorPlanIn');
        inner.style.height = `${height}px`;
        inner.innerHTML = html;
        const fit = () => {
            const scale = plan.clientWidth / 960;
            inner.style.transform = `scale(${scale})`;
            plan.style.height = `${height * scale}px`;
        };
        fit();
        if (!floorState.observer) {
            floorState.observer = new ResizeObserver(() => { if (document.getElementById('floorSplit').offsetParent) { const p = document.getElementById('floorPlanDraw'), i = document.getElementById('floorPlanIn'); const sc = p.clientWidth / 960; i.style.transform = `scale(${sc})`; p.style.height = `${parseFloat(i.style.height) * sc}px`; } });
            floorState.observer.observe(plan);
            document.getElementById('floorPlanIn').addEventListener('click', (e) => {
                const b = e.target.closest('.floor-tbl');
                if (!b) return;
                floorState.sel = floorState.sel === b.dataset.table ? null : b.dataset.table;
                renderFloorDrawing();
                renderFloorPane();
            });
            document.getElementById('floorPane').addEventListener('click', onFloorPaneClick);
        }
    }

    function renderFloorPane() {
        const pane = document.getElementById('floorPane');
        const table = state.tables.find(tb => tb.tableNumber === floorState.sel);
        const btn = (act, label, extra = '', cls = '') => `<button type="button" class="floor-act ${cls}" data-act="${act}" ${extra}>${escapeHtml(label)}</button>`;
        if (!table) {
            const up = floorState.reservations.filter(r => !r.isWaitlist && r.status === 0).sort((a, b) => new Date(a.startsAtUtc) - new Date(b.startsAtUtc)).slice(0, 3);
            const wl = floorState.reservations.filter(r => r.isWaitlist && r.status === 0);
            const li = (items, sub) => items.length ? `<ul class="needs-list">${items.map(r => `<li><button type="button" data-go-booking="${escapeHtml(r.id)}"><b>${escapeHtml(r.guestName)} · ${r.covers}</b><span>${escapeHtml(sub(r))}</span></button></li>`).join('')}</ul>` : '';
            pane.innerHTML = `<h3>${escapeHtml(t('needs.title'))}</h3>${needsState.items.length ? `<ul class="needs-list">${needsState.items.slice(0, 6).map(i => `<li><button type="button" disabled><b>${escapeHtml(i.title)}</b><span>${escapeHtml(i.sub)}</span></button></li>`).join('')}</ul>` : `<p class="needs-empty">${escapeHtml(t('needs.empty'))}</p>`}
                <h3>${escapeHtml(t('floor.coming_up'))}</h3>${li(up, r => `${bkTime(r.startsAtUtc)} · ${r.tableNumber || '—'}`) || `<p class="needs-empty">${escapeHtml(t('bookings.empty'))}</p>`}
                <h3>${escapeHtml(t('bookings.waitlist_title'))}</h3>${li(wl, r => t('bookings.waited', { minutes: Math.max(0, Math.round((Date.now() - new Date(r.startsAtUtc).getTime()) / 60000)) })) || `<p class="needs-empty">${escapeHtml(t('bookings.waitlist_empty'))}</p>`}`;
            return;
        }
        const s = tableServiceState(table, floorState.tickets);
        const held = state.heldByTable?.[table.tableNumber];
        const fits = s === 'free' ? floorState.reservations.find(r => r.isWaitlist && r.status === 0 && r.covers <= table.capacity) : null;
        pane.innerHTML = `<div class="floor-pane-h"><b>${escapeHtml(table.tableNumber)}</b><span class="floor-tag s-${s}">${escapeHtml(floorStateLabel(s))}</span><button type="button" data-act="close" aria-label="${escapeHtml(t('bookings.close'))}">✕</button></div>
            <p class="needs-empty">${escapeHtml(t('floor.table_capacity', { capacity: table.capacity }))}${table.coversCount > 0 && s !== 'free' ? ' · ' + escapeHtml(t('floor.table_covers_active', { count: table.coversCount })) : ''}${table.assignedWaiterName && s !== 'free' ? ' · ' + escapeHtml(table.assignedWaiterName) : ''}</p>
            ${Number(table.activeOrderTotalTtc) > 0 ? `<p><b>${Number(table.activeOrderTotalTtc).toFixed(2)} €</b></p>` : ''}
            ${held ? `<p class="needs-empty">${escapeHtml(t('bookings.held', { time: held }))}</p>` : ''}
            <div class="floor-acts">${btn('open', s === 'free' ? t('floor.act_open') : t('floor.act_recall'), '', 'primary')}${fits ? btn('seatw', t('floor.act_seat_waiting', { name: fits.guestName }), `data-w="${escapeHtml(fits.id)}"`) : ''}${s === 'cooking' || s === 'late' ? btn('kds', t('floor.act_see_ticket')) : ''}</div>`;
    }

    async function onFloorPaneClick(e) {
        const go = e.target.closest('[data-go-booking]');
        if (go) { switchView('bookingsView'); return; }
        const b = e.target.closest('[data-act]');
        if (!b) return;
        const table = floorState.sel;
        if (b.dataset.act === 'close') { floorState.sel = null; renderFloorDrawing(); renderFloorPane(); return; }
        if (b.dataset.act === 'open') {
            await loadActiveTableOrder(table);
            switchView('posView');
            showToast(t('floor.table_recalled_toast', { number: table }), 'info');
        } else if (b.dataset.act === 'kds') {
            switchView('kdsView');
        } else if (b.dataset.act === 'seatw') {
            const res = await fetch(`/api/reservations/${b.dataset.w}/seat`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ tableNumber: table, operatorId: state.operator?.id || null, waiterName: state.operator?.name || null }) });
            if (res.ok) { showToast(t('bookings.seated_toast', { table }), 'success'); loadFloorPlanData(); } else { showToast(await readApiError(res, t('bookings.save_error')), 'error'); }
        }
    }

    document.querySelectorAll('[data-floor-mode]').forEach(b => b.addEventListener('click', () => {
        floorState.mode = b.dataset.floorMode;
        try { localStorage.setItem('pos_floor_mode', floorState.mode); } catch { /* stockage indisponible */ }
        renderFloorPlan();
    }));
    setInterval(() => { if (document.getElementById('floorPlanView')?.classList.contains('active')) renderFloorPlan(); }, 15000);

    function renderFloorCards() {
        elements.floorTablesGrid.innerHTML = '';
        state.tables.forEach(table => {
            const card = document.createElement('div');
            const statusClass = getTableStatusClass(table.status);
            card.className = `table-card ${statusClass}`;
            card.dataset.table = table.tableNumber;
            const total = Number(table.activeOrderTotalTtc || 0);
            const totalHtml = total > 0
                ? `<div class="table-total">💶 ${total.toFixed(2)} €</div>`
                : (table.status !== 0 ? `<div class="table-sub" style="font-weight:700;color:var(--text-muted);margin-top:4px;">${t('floor.table_total_zero')}</div>` : '');

            card.innerHTML = `
                <div class="table-num">${escapeHtml(table.tableNumber)}</div>
                <div class="table-sub">${t('floor.table_capacity', { capacity: table.capacity })}</div>
                <div class="table-sub">${t('floor.table_status_label', { status: getTableStatusLabel(table.status) })}</div>
                <div class="table-sub">${t('floor.table_waiter', { name: escapeHtml(table.assignedWaiterName || '—') })}</div>
                ${table.coversCount > 0 ? `<div style="font-size:0.75rem;color:var(--success);font-weight:700;margin-top:4px;">${t('floor.table_covers_active', { count: table.coversCount })}</div>` : ''}
                ${totalHtml}
                ${state.heldByTable?.[table.tableNumber] ? `<div class="table-held">${escapeHtml(t('bookings.held', { time: state.heldByTable[table.tableNumber] }))}</div>` : ''}
            `;

            card.addEventListener('click', async () => {
                await loadActiveTableOrder(table.tableNumber);
                switchView('posView');
                showToast(t('floor.table_recalled_toast', { number: table.tableNumber }), 'info');
            });
            elements.floorTablesGrid.appendChild(card);
        });
    }

    // ==================== KITCHEN KDS ====================
    const kdsState = { station: 'ALL', tickets: [] };

    async function loadKdsData() {
        try {
            const res = await fetch('/api/kds/tickets');
            renderKdsBoard(await res.json());
        } catch (err) {
            console.error('Erreur KDS:', err);
        }
    }

    const ticketAgeMs = (k, now) => now - new Date(k.dispatchedAtUtc).getTime();
    const mmss = (ms) => { const s = Math.max(0, Math.floor(ms / 1000)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`; };

    function renderKdsBoard(tickets) {
        kdsState.tickets = tickets;
        const now = Date.now(), target = KITCHEN_TARGET_MINUTES * 60000;
        const mine = tickets.filter(k => kdsState.station === 'ALL' || k.stationId === kdsState.station);
        elements.kdsPendingCards.innerHTML = '';
        elements.kdsInPrepCards.innerHTML = '';
        elements.kdsReadyCards.innerHTML = '';
        let pendingCount = 0, inPrepCount = 0, readyCount = 0;

        mine.forEach(ticket => {
            const open = ticket.status === 0 || ticket.status === 1;
            const age = ticketAgeMs(ticket, now), late = open && age > target;
            const card = document.createElement('div');
            card.className = `kds-ticket-card${late ? ' late' : ''}`;
            card.innerHTML = `
                <div class="ticket-header">
                    <span>${escapeHtml(ticket.tableNumber)}</span>
                    <small>${escapeHtml(ticket.stationId || 'HOT')}${open ? ` · <time>${mmss(age)}</time>` : ''}</small>
                </div>
                ${open ? `<div class="ticket-bar" aria-hidden="true"><i style="width:${Math.min(100, age / target * 100).toFixed(0)}%"></i></div>` : ''}
                <div class="ticket-items">
                    ${ticket.items ? ticket.items.map(i => i.status === 3
                        ? `<div class="kds-item-cancelled"><s>• ${i.quantity}x ${escapeHtml(i.productName)}</s> <strong>${escapeHtml(t('kitchen.cancelled_tag'))}</strong></div>`
                        : `<div>• ${i.quantity}x ${escapeHtml(i.productName)}${i.seatNumber != null ? ` <span class="kds-seat">${escapeHtml(t('kitchen.seat_tag', { n: Number(i.seatNumber) }))}</span>` : ''}${i.cancelledQuantity > 0 ? ` <strong>(${escapeHtml(t('kitchen.cancelled_tag'))} ${i.cancelledQuantity})</strong>` : ''}</div>`).join('') : t('kitchen.default_dish')}
                </div>
                ${late ? `<span class="ticket-late">${escapeHtml(t('kitchen.late_tag'))}</span>` : ''}
            `;
            card.addEventListener('click', async () => {
                await fetch(`/api/kds/tickets/${ticket.id}/bump`, { method: 'POST' });
                showToast(t('kitchen.ticket_bumped_toast', { table: ticket.tableNumber }), 'success');
                loadKdsData();
            });
            if (ticket.status === 0 || ticket.status === 'Pending') {
                elements.kdsPendingCards.appendChild(card);
                pendingCount++;
            } else if (ticket.status === 1 || ticket.status === 'InPreparation') {
                elements.kdsInPrepCards.appendChild(card);
                inPrepCount++;
            } else if (ticket.status === 2 || ticket.status === 'Ready') {
                elements.kdsReadyCards.appendChild(card);
                readyCount++;
            }
        });

        elements.countPending.textContent = pendingCount;
        elements.countInPrep.textContent = inPrepCount;
        elements.countReady.textContent = readyCount;
        renderKdsExtras(tickets, mine, now, target);
    }

    /** Tuiles, compteurs par poste, « à cuire » et « récemment sortis » (calculés sur les 50 derniers bons du serveur). */
    function renderKdsExtras(all, mine, now, target) {
        const open = mine.filter(k => k.status === 0 || k.status === 1);
        const late = open.filter(k => ticketAgeMs(k, now) > target);
        const startOfDay = new Date(); startOfDay.setHours(0, 0, 0, 0);
        const served = all.filter(k => k.completedAtUtc && new Date(k.completedAtUtc) >= startOfDay);
        const durations = served.map(k => new Date(k.completedAtUtc) - new Date(k.dispatchedAtUtc)).filter(d => d >= 0);
        const avg = durations.length ? durations.reduce((s, d) => s + d, 0) / durations.length : null;
        const lastHour = served.filter(k => now - new Date(k.completedAtUtc).getTime() <= 3600000).length;
        const tile = (n, key, sub, extra = '') => `<div class="floor-stat${extra}"><b>${n}</b><span>${escapeHtml(t(key))}</span><small>${escapeHtml(sub)}</small></div>`;
        document.getElementById('kdsStats').innerHTML =
            tile(open.length, 'kitchen.stat_open', open.length ? t('kitchen.oldest', { time: bkTime(open.reduce((a, b) => new Date(a.dispatchedAtUtc) < new Date(b.dispatchedAtUtc) ? a : b).dispatchedAtUtc) }) : t('kitchen.rail_clear')) +
            tile(late.length, 'kitchen.stat_late', t('kitchen.over_target', { minutes: KITCHEN_TARGET_MINUTES }), late.length ? ' warn' : '') +
            tile(avg == null ? '—' : mmss(avg), 'kitchen.stat_avg', t('kitchen.target', { minutes: KITCHEN_TARGET_MINUTES })) +
            tile(lastHour, 'kitchen.stat_out', t('kitchen.tickets_served'));

        const counts = { ALL: all.filter(k => k.status === 0 || k.status === 1).length };
        all.filter(k => k.status === 0 || k.status === 1).forEach(k => { counts[k.stationId] = (counts[k.stationId] || 0) + 1; });
        elements.kdsFilterBtns.forEach(b => {
            let small = b.querySelector('small');
            if (!small) { small = document.createElement('small'); b.append(' ', small); }
            small.textContent = counts[b.dataset.station] || 0;
            b.classList.toggle('active', b.dataset.station === kdsState.station);
        });

        const agg = {};
        open.forEach(k => (k.items || []).forEach(i => { agg[i.productName] = (agg[i.productName] || 0) + i.quantity; }));
        const rows = Object.entries(agg).sort((a, b) => b[1] - a[1]);
        document.getElementById('kdsAllDay').innerHTML = rows.length
            ? rows.map(([name, q]) => `<div class="kds-ad"><span>${escapeHtml(name)}</span><b>×${q}</b></div>`).join('')
            : `<p class="needs-empty">${escapeHtml(t('kitchen.allday_empty'))}</p>`;
        const bumped = all.filter(k => k.completedAtUtc).sort((a, b) => new Date(b.completedAtUtc) - new Date(a.completedAtUtc)).slice(0, 5);
        document.getElementById('kdsBumped').innerHTML = bumped.length
            ? bumped.map(k => `<li class="bk-item"><span><strong>${escapeHtml(k.tableNumber)}</strong> · ${(k.items || []).reduce((s, i) => s + i.quantity, 0)}<small>${escapeHtml(t('kitchen.out_in', { time: mmss(new Date(k.completedAtUtc) - new Date(k.dispatchedAtUtc)) }))}</small></span></li>`).join('')
            : `<li class="needs-empty">${escapeHtml(t('kitchen.bumped_empty'))}</li>`;
    }

    elements.kdsFilterBtns.forEach(b => b.addEventListener('click', () => {
        kdsState.station = b.dataset.station;
        renderKdsBoard(kdsState.tickets);
    }));
    setInterval(() => { if (document.getElementById('kdsView')?.classList.contains('active')) renderKdsBoard(kdsState.tickets); }, 15000);

    // ==================== STOCK : INGRÉDIENTS ET FICHES TECHNIQUES ====================
    // Quantités en millièmes d'unité de base (g, ml, pièce) ; prix en milli-centimes par unité de base.
    let stockIngredients = [];
    let recipeLines = [];       // [{ ingredientId, quantityMilli }] de la fiche en cours d'édition
    let recipeDirty = false;

    const stockUnitKey = (u) => t('stock.unit_short_' + u);
    const priceToMilli = (unit, v) => Math.round(v * (unit === 'piece' ? 100000 : 100));
    const milliToPrice = (unit, m) => m / (unit === 'piece' ? 100000 : 100);
    const priceUnitLabel = (unit) => t(unit === 'g' ? 'stock.price_per_kg' : unit === 'ml' ? 'stock.price_per_l' : 'stock.price_per_piece');

    async function stockError(res) {
        let data = {};
        try { data = await res.json(); } catch { /* corps vide */ }
        const key = 'stock.err.' + data.code;
        const text = data.code && t(key) !== key ? t(key, { list: (data.products || []).join(', ') }) : t('stock.err.generic');
        return text;
    }

    async function loadAdminStock() {
        const res = await fetch('/api/stock/ingredients');
        stockIngredients = res.ok ? await res.json() : [];
        loadStockSettings();
        const list = document.getElementById('stockList');
        if (!list) return;
        list.innerHTML = stockIngredients.length ? '' : `<p class="text-muted">${escapeHtml(t('stock.empty'))}</p>`;
        stockIngredients.forEach(i => {
            const row = document.createElement('div');
            row.className = 'stock-row';
            row.style.cssText = 'display:flex; justify-content:space-between; align-items:center; gap:8px; padding:8px 0; border-bottom:1px solid rgb(var(--veil) / 0.08);';
            const price = i.isPreparation ? '' : ` · ${milliToPrice(i.unit, i.unitCostMilliCents).toFixed(2)} ${escapeHtml(priceUnitLabel(i.unit))}`;
            row.innerHTML = `
                <div><strong>${escapeHtml(i.name)}</strong> <span class="text-muted">${escapeHtml(stockUnitKey(i.unit))}${i.isPreparation ? ' · ' + escapeHtml(t('stock.prep_badge')) : price}</span>
                    ${i.isPreparation ? '' : `<span class="stock-level${i.lowStockMilli != null && i.stockMilli <= i.lowStockMilli ? ' low' : ''}" data-stock="${escapeHtml(i.id)}"> · ${escapeHtml(t('stock.level', { qty: i.stockMilli / 1000, unit: stockUnitKey(i.unit) }))}</span>`}</div>
                <div style="display:flex; gap:6px;">
                    ${i.isPreparation ? '' : `<button class="btn-archive" data-op="receipt">${escapeHtml(t('stock.op_receipt'))}</button>
                    <button class="btn-archive" data-op="count">${escapeHtml(t('stock.op_count'))}</button>
                    <button class="btn-archive" data-op="loss">${escapeHtml(t('stock.op_loss'))}</button>
                    <button class="btn-archive" data-op="history">${escapeHtml(t('stock.op_history'))}</button>`}
                    <button class="btn-archive btn-edit-ing" data-id="${escapeHtml(i.id)}">${t('admin.btn_edit_row')}</button>
                    <button class="btn-archive btn-del-ing" data-id="${escapeHtml(i.id)}">🗑</button>
                </div>`;
            row.querySelectorAll('[data-op]').forEach(b => b.addEventListener('click', () => openStockOp(b.dataset.op, i)));
            row.querySelector('.btn-edit-ing').addEventListener('click', () => fillStockForm(i));
            row.querySelector('.btn-del-ing').addEventListener('click', async () => {
                if (!confirm(t('stock.confirm_delete', { name: i.name }))) return;
                const r = await fetch(`/api/stock/ingredients/${i.id}`, { method: 'DELETE' });
                if (!r.ok) { showToast(await stockError(r), 'error'); return; }
                showToast(t('stock.deleted_toast'), 'info');
                await loadAdminStock();
            });
            list.appendChild(row);
        });
    }

    /** Annulation d'un reçu par avoir, avec la case « produit non consommé » qui remet les ingrédients en stock. */
    function openVoidReceipt(receiptId, number) {
        document.getElementById('voidReceiptModal')?.remove();
        const overlay = document.createElement('div');
        overlay.className = 'modal-overlay active';
        overlay.id = 'voidReceiptModal';
        overlay.innerHTML = `
            <div class="modal-card">
                <div class="modal-header"><h3>${escapeHtml(t('takings.void_title', { number }))}</h3></div>
                <p class="text-muted" style="margin:0;">${escapeHtml(t('takings.void_hint'))}</p>
                <label style="display:flex; align-items:center; gap:10px; cursor:pointer;">
                    <input type="checkbox" id="voidRestock" style="width:18px; height:18px;">
                    <span>${escapeHtml(t('takings.void_restock'))}</span>
                </label>
                <div style="display:flex; justify-content:flex-end; gap:10px;">
                    <button type="button" class="btn-archive" data-act="cancel">${escapeHtml(t('common.cancel'))}</button>
                    <button type="button" class="btn-primary" data-act="ok">${escapeHtml(t('takings.void_confirm'))}</button>
                </div>
            </div>`;
        document.body.appendChild(overlay);
        overlay.addEventListener('click', async (e) => {
            const act = e.target.closest('[data-act]')?.dataset.act;
            if (act === 'cancel') { overlay.remove(); return; }
            if (act !== 'ok') return;
            const voidBody = { terminalId: '', operatorId: '00000000-0000-0000-0000-000000000000', restock: overlay.querySelector('#voidRestock').checked };
            const res = await fetch(`/api/checkout/void/${encodeURIComponent(receiptId)}`, {
                method: 'POST', headers: { 'Content-Type': 'application/json', 'Idempotency-Key': intentKey(`void:${receiptId}`, voidBody) },
                body: JSON.stringify(voidBody)
            });
            intentAttempts.delete(`void:${receiptId}`);
            if (!res.ok) { showToast(await readApiError(res, t('takings.void_error')), 'error'); return; }
            overlay.remove();
            showToast(t('takings.void_done', { number }), 'success');
            loadTakings();
            refreshNeeds();
        });
    }

    // ---- Réception, inventaire, perte, historique (clavier numérique intégré : pas de clavier système en salle)
    function openStockOp(op, ing) {
        if (op === 'history') { openStockHistory(ing); return; }
        document.getElementById('stockOpModal')?.remove();
        const overlay = document.createElement('div');
        overlay.className = 'modal-overlay active';
        overlay.id = 'stockOpModal';
        const withPrice = op === 'receipt';
        overlay.innerHTML = `
            <div class="modal-card" style="max-height:92vh; overflow-y:auto;">
                <div class="modal-header"><h3>${escapeHtml(t('stock.op_' + op))} — ${escapeHtml(ing.name)}</h3></div>
                <div class="admin-form" style="display:flex; flex-direction:column; gap:10px;">
                    <label>${escapeHtml(t(op === 'count' ? 'stock.counted_label' : 'stock.qty_label'))} (${escapeHtml(stockUnitKey(ing.unit))})
                        <input type="text" id="stockOpQty" inputmode="none" readonly data-pad="1" style="font-size:1.4rem;"></label>
                    ${withPrice ? `<label>${escapeHtml(t('stock.price_label'))} (${escapeHtml(priceUnitLabel(ing.unit))})
                        <input type="text" id="stockOpPrice" inputmode="none" readonly data-pad="1" value="${milliToPrice(ing.unit, ing.unitCostMilliCents)}"></label>` : ''}
                    <label>${escapeHtml(t('stock.note_label'))} <input type="text" id="stockOpNote" maxlength="200"></label>
                    <div class="stock-keypad">${['7','8','9','4','5','6','1','2','3','.','0','⌫'].map(k => `<button type="button" data-k="${k}">${k}</button>`).join('')}</div>
                    <div style="display:flex; justify-content:flex-end; gap:10px;">
                        <button type="button" class="btn-archive" data-act="cancel">${escapeHtml(t('common.cancel'))}</button>
                        <button type="button" class="btn-primary" data-act="ok">${escapeHtml(t('stock.save'))}</button>
                    </div>
                </div>
            </div>`;
        document.body.appendChild(overlay);
        let active = overlay.querySelector('#stockOpQty');
        overlay.querySelectorAll('[data-pad]').forEach(el => el.addEventListener('focus', () => { active = el; }));
        overlay.querySelector('.stock-keypad').addEventListener('click', (e) => {
            const k = e.target.closest('[data-k]')?.dataset.k;
            if (!k) return;
            active.value = k === '⌫' ? active.value.slice(0, -1) : (k === '.' && active.value.includes('.') ? active.value : active.value + k);
        });
        overlay.addEventListener('click', async (e) => {
            const act = e.target.closest('[data-act]')?.dataset.act;
            if (act === 'cancel') { overlay.remove(); return; }
            if (act !== 'ok') return;
            const qty = parseFloat(overlay.querySelector('#stockOpQty').value);
            if (isNaN(qty) || qty < (op === 'count' ? 0 : 0.001)) return;
            const note = overlay.querySelector('#stockOpNote').value.trim() || null;
            const qtyMilli = Math.round(qty * 1000);
            const body = op === 'receipt'
                ? { ingredientId: ing.id, quantityMilli: qtyMilli, unitCostMilliCents: priceToMilli(ing.unit, parseFloat(overlay.querySelector('#stockOpPrice').value) || 0), note }
                : op === 'count' ? { ingredientId: ing.id, countedMilli: qtyMilli, note } : { ingredientId: ing.id, quantityMilli: qtyMilli, note };
            const res = await fetch(`/api/stock/${op === 'loss' ? 'losses' : op + 's'}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
            if (!res.ok) { showToast(await stockError(res), 'error'); return; }
            if (op === 'count') {
                const r = await res.json();
                showToast(t('stock.count_result', { variance: r.varianceMilli / 1000, unit: stockUnitKey(ing.unit), value: (r.valueCents / 100).toFixed(2) }), 'info');
            } else {
                showToast(t('stock.saved_toast'), 'success');
            }
            overlay.remove();
            await loadAdminStock();
            refreshNeeds();
        });
    }

    async function openStockHistory(ing) {
        document.getElementById('stockOpModal')?.remove();
        const res = await fetch(`/api/stock/movements?ingredientId=${ing.id}`);
        const rows = res.ok ? await res.json() : [];
        const overlay = document.createElement('div');
        overlay.className = 'modal-overlay active';
        overlay.id = 'stockOpModal';
        overlay.innerHTML = `
            <div class="modal-card" style="max-height:92vh; overflow-y:auto;">
                <div class="modal-header"><h3>${escapeHtml(t('stock.op_history'))} — ${escapeHtml(ing.name)}</h3></div>
                <div id="stockHistoryRows">${rows.length ? rows.map(m => `<div style="display:flex; justify-content:space-between; gap:8px; padding:4px 0; border-bottom:1px solid rgb(var(--veil) / 0.08);">
                        <span>${escapeHtml(t('stock.kind_' + m.kind))}${m.note ? ' · ' + escapeHtml(m.note) : ''}<br><small class="text-muted">${escapeHtml(new Date(m.createdAtUtc).toLocaleString())}</small></span>
                        <strong>${m.quantityMilli > 0 ? '+' : ''}${m.quantityMilli / 1000} ${escapeHtml(stockUnitKey(ing.unit))}</strong></div>`).join('') : `<p class="text-muted">${escapeHtml(t('stock.history_empty'))}</p>`}</div>
                <div style="display:flex; justify-content:flex-end; margin-top:10px;"><button type="button" class="btn-archive" data-act="cancel">${escapeHtml(t('common.cancel'))}</button></div>
            </div>`;
        document.body.appendChild(overlay);
        overlay.addEventListener('click', (e) => { if (e.target.closest('[data-act="cancel"]')) overlay.remove(); });
    }

    async function loadStockSettings() {
        const box = document.getElementById('stockAutoUnavailable');
        if (!box) return;
        const res = await fetch('/api/stock/settings');
        if (!res.ok) return;
        const settings = await res.json();
        box.checked = !!settings.autoUnavailableOnStockOut;
        const printBox = document.getElementById('stockPrintAllergens'), disclaimer = document.getElementById('stockDisclaimer');
        printBox.checked = !!settings.printAllergensOnKitchenTicket;
        disclaimer.value = settings.allergenDisclaimer || '';
        const save = async () => {
            const body = { autoUnavailableOnStockOut: box.checked, printAllergensOnKitchenTicket: printBox.checked, allergenDisclaimer: disclaimer.value.trim() || null };
            const r = await fetch('/api/stock/settings', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
            if (r.ok) Object.assign(settings, await r.json()); else showToast(await stockError(r), 'error');
        };
        box.onchange = save;
        printBox.onchange = save;
        disclaimer.onchange = save;
    }

    function syncStockUnit() {
        const unit = document.getElementById('stockUnit').value;
        document.getElementById('stockPriceUnit').textContent = priceUnitLabel(unit);
        document.querySelectorAll('.stock-qty-unit').forEach(el => { el.textContent = stockUnitKey(unit); });
        const isPrep = document.getElementById('stockIsPrep').checked;
        document.getElementById('stockYieldGroup').style.display = isPrep ? '' : 'none';
        document.getElementById('stockPrice').disabled = isPrep;
    }

    function renderStockAllergens(mask) {
        document.getElementById('stockAllergens').innerHTML = ALLERGEN_KEYS.map((k, i) => `
            <label class="allergen-chip-check">
                <input type="checkbox" data-bit="${i}" ${mask & (1 << i) ? 'checked' : ''}>
                <span>${escapeHtml(t('allergen.' + k))}</span>
            </label>`).join('');
    }

    function fillStockForm(i) {
        document.getElementById('stockId').value = i?.id || '';
        document.getElementById('stockFormTitle').textContent = t(i ? 'stock.edit_title' : 'stock.new_title');
        document.getElementById('stockName').value = i?.name || '';
        document.getElementById('stockUnit').value = i?.unit || 'g';
        document.getElementById('stockUnit').disabled = false;
        document.getElementById('stockPrice').value = i ? milliToPrice(i.unit, i.unitCostMilliCents) : 0;
        document.getElementById('stockLow').value = i?.lowStockMilli != null ? i.lowStockMilli / 1000 : '';
        document.getElementById('stockIsPrep').checked = !!i?.isPreparation;
        document.getElementById('stockYield').value = i?.yieldMilli != null ? i.yieldMilli / 1000 : '';
        renderStockAllergens(i?.allergenMask || 0);
        syncStockUnit();
    }

    function setupStockForm() {
        const form = document.getElementById('formStockIngredient');
        if (!form) return;
        document.getElementById('stockUnit').addEventListener('change', syncStockUnit);
        document.getElementById('stockIsPrep').addEventListener('change', syncStockUnit);
        document.getElementById('btnStockReset').addEventListener('click', () => fillStockForm(null));
        form.addEventListener('submit', async (e) => {
            e.preventDefault();
            const id = document.getElementById('stockId').value;
            const unit = document.getElementById('stockUnit').value;
            const isPrep = document.getElementById('stockIsPrep').checked;
            const low = document.getElementById('stockLow').value;
            let mask = 0;
            document.querySelectorAll('#stockAllergens input:checked').forEach(cb => { mask |= 1 << Number(cb.dataset.bit); });
            const body = {
                name: document.getElementById('stockName').value.trim(),
                unit,
                // Le prix d'une préparation est recalculé depuis sa fiche : on garde celui du serveur.
                unitCostMilliCents: isPrep ? (stockIngredients.find(x => x.id === id)?.unitCostMilliCents || 0) : priceToMilli(unit, parseFloat(document.getElementById('stockPrice').value) || 0),
                isPreparation: isPrep,
                yieldMilli: isPrep ? Math.round((parseFloat(document.getElementById('stockYield').value) || 0) * 1000) : null,
                allergenMask: mask,
                lowStockMilli: low === '' ? null : Math.round(parseFloat(low) * 1000),
                isActive: stockIngredients.find(x => x.id === id)?.isActive ?? true
            };
            const res = await fetch(id ? `/api/stock/ingredients/${id}` : '/api/stock/ingredients', {
                method: id ? 'PUT' : 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(body)
            });
            if (!res.ok) { showToast(await stockError(res), 'error'); return; }
            showToast(t('stock.saved_toast'), 'success');
            fillStockForm(null);
            await loadAdminStock();
        });
        fillStockForm(null);
    }

    /** Coût affiché en direct : même formule que le serveur (Σ quantité × prix, arrondi au demi supérieur une seule fois). */
    function recipeCostCents() {
        const sum = recipeLines.reduce((acc, l) => acc + l.quantityMilli * (stockIngredients.find(i => i.id === l.ingredientId)?.unitCostMilliCents || 0), 0);
        return Math.floor(sum / 1e6 + 0.5);
    }

    function renderRecipeEditor() {
        const box = document.getElementById('editProdRecipeLines');
        box.innerHTML = recipeLines.length ? '' : `<p class="text-muted" style="margin:0;">${escapeHtml(t('stock.recipe_none'))}</p>`;
        recipeLines.forEach((l, idx) => {
            const ing = stockIngredients.find(i => i.id === l.ingredientId);
            const row = document.createElement('div');
            row.style.cssText = 'display:flex; justify-content:space-between; align-items:center; gap:8px; padding:4px 0;';
            row.innerHTML = `<span>${escapeHtml(ing?.name || '?')}</span><span>${l.quantityMilli / 1000} ${escapeHtml(ing ? stockUnitKey(ing.unit) : '')}
                <button type="button" class="btn-archive" data-idx="${idx}" aria-label="${escapeHtml(t('stock.recipe_remove'))}">✕</button></span>`;
            row.querySelector('button').addEventListener('click', () => { recipeLines.splice(idx, 1); recipeDirty = true; renderRecipeEditor(); });
            box.appendChild(row);
        });
        document.getElementById('editRecipeCost').textContent = recipeLines.length ? `${(recipeCostCents() / 100).toFixed(2)} €` : '—';
        const select = document.getElementById('editRecipeIngredient');
        const used = new Set(recipeLines.map(l => l.ingredientId));
        select.innerHTML = stockIngredients.filter(i => i.isActive && !used.has(i.id))
            .map(i => `<option value="${escapeHtml(i.id)}">${escapeHtml(i.name)}</option>`).join('');
        syncRecipeQtyUnit();
    }

    function syncRecipeQtyUnit() {
        const ing = stockIngredients.find(i => i.id === document.getElementById('editRecipeIngredient').value);
        document.getElementById('editRecipeQtyUnit').textContent = ing ? stockUnitKey(ing.unit) : '';
    }

    async function openRecipeEditor(productId) {
        recipeDirty = false;
        const [ingRes, recRes] = await Promise.all([fetch('/api/stock/ingredients'), fetch(`/api/catalog/products/${productId}/recipe`)]);
        stockIngredients = ingRes.ok ? await ingRes.json() : [];
        recipeLines = recRes.ok ? (await recRes.json()).lines : [];
        renderRecipeEditor();
    }

    // ---- Consommation des options de modificateur : quantité ajoutée (ou retirée si négative) par portion vendue.
    let optionConsumption = {};   // optionId -> [{ ingredientId, deltaQuantityMilli }]
    let optionsDirty = new Set();

    async function openOptionConsumption(product) {
        optionConsumption = {}; optionsDirty = new Set();
        const options = (product.modifierGroups || []).flatMap(g => (g.options || []).map(o => ({ id: o.id, name: `${g.groupName || g.name || ''} · ${o.name}` })));
        const box = document.getElementById('editProdOptions');
        document.getElementById('editProdOptionsSet').style.display = options.length ? '' : 'none';
        if (!options.length) { box.innerHTML = ''; return; }
        await Promise.all(options.map(async o => {
            const res = await fetch(`/api/catalog/modifier-options/${o.id}/consumption`);
            optionConsumption[o.id] = res.ok ? await res.json() : [];
        }));
        renderOptionConsumption(options);
    }

    function renderOptionConsumption(options) {
        const raw = stockIngredients.filter(i => i.isActive && !i.isPreparation);
        const box = document.getElementById('editProdOptions');
        box.innerHTML = options.map(o => `
            <div class="opt-cons" data-option="${escapeHtml(o.id)}" style="padding:6px 0; border-bottom:1px solid rgb(var(--veil) / 0.08);">
                <strong>${escapeHtml(o.name)}</strong>
                ${(optionConsumption[o.id] || []).map((c, idx) => {
                    const ing = stockIngredients.find(i => i.id === c.ingredientId);
                    return `<div style="display:flex; justify-content:space-between;"><span>${escapeHtml(ing?.name || '?')}</span><span>${c.deltaQuantityMilli > 0 ? '+' : ''}${c.deltaQuantityMilli / 1000} ${escapeHtml(ing ? stockUnitKey(ing.unit) : '')} <button type="button" class="btn-archive" data-rm="${idx}" aria-label="${escapeHtml(t('stock.recipe_remove'))}">✕</button></span></div>`;
                }).join('')}
                <div style="display:flex; gap:6px; margin-top:4px; flex-wrap:wrap;">
                    <select class="opt-ing" style="flex:2 1 120px; min-width:0;">${raw.map(i => `<option value="${escapeHtml(i.id)}">${escapeHtml(i.name)}</option>`).join('')}</select>
                    <input type="number" class="opt-qty" step="any" style="flex:1 1 70px; min-width:0;" placeholder="${escapeHtml(t('stock.option_qty_hint'))}">
                    <button type="button" class="btn-archive" data-add>${escapeHtml(t('stock.recipe_add'))}</button>
                </div>
            </div>`).join('');
        box.onclick = (e) => {
            const row = e.target.closest('.opt-cons'); if (!row) return;
            const id = row.dataset.option;
            const rm = e.target.closest('[data-rm]');
            if (rm) { optionConsumption[id].splice(Number(rm.dataset.rm), 1); optionsDirty.add(id); renderOptionConsumption(options); return; }
            if (!e.target.closest('[data-add]')) return;
            const ingredientId = row.querySelector('.opt-ing').value;
            const delta = Math.round((parseFloat(row.querySelector('.opt-qty').value) || 0) * 1000);
            if (!ingredientId || delta === 0 || optionConsumption[id].some(c => c.ingredientId === ingredientId)) return;
            optionConsumption[id].push({ ingredientId, deltaQuantityMilli: delta });
            optionsDirty.add(id);
            renderOptionConsumption(options);
        };
    }

    async function saveOptionConsumptions() {
        for (const id of optionsDirty) {
            const res = await fetch(`/api/catalog/modifier-options/${id}/consumption`, {
                method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ items: optionConsumption[id] })
            });
            if (!res.ok) { showToast(await stockError(res), 'error'); return false; }
        }
        optionsDirty = new Set();
        return true;
    }

    function setupRecipeEditor() {
        const select = document.getElementById('editRecipeIngredient');
        if (!select) return;
        select.addEventListener('change', syncRecipeQtyUnit);
        document.getElementById('btnRecipeAdd').addEventListener('click', () => {
            const qty = Math.round((parseFloat(document.getElementById('editRecipeQty').value) || 0) * 1000);
            if (!select.value || qty <= 0) return;
            recipeLines.push({ ingredientId: select.value, quantityMilli: qty });
            recipeDirty = true;
            document.getElementById('editRecipeQty').value = '';
            renderRecipeEditor();
        });
    }

    /** Enregistre la fiche si elle a changé ; false (avec message) si le serveur la refuse. */
    async function saveRecipeIfDirty(productId) {
        if (!recipeDirty) return true;
        const res = await fetch(`/api/catalog/products/${productId}/recipe`, {
            method: 'PUT',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ lines: recipeLines })
        });
        if (!res.ok) { showToast(await stockError(res), 'error'); return false; }
        recipeDirty = false;
        return true;
    }

    // ==================== TIROIR-CAISSE ET ALERTES ====================
    const cashEur = (cents) => `<bdi dir="ltr">${(cents / 100).toFixed(2)} €</bdi>`;
    const CASH_DENOMINATIONS = [50000, 20000, 10000, 5000, 2000, 1000, 500, 200, 100, 50, 20, 10, 5, 2, 1];
    let cashState = { session: null, history: [], isManager: false };

    async function cashError(res) {
        let data = {};
        try { data = await res.json(); } catch { /* corps vide */ }
        const key = 'cash.err.' + data.code;
        return data.code && t(key) !== key ? t(key) : (data.message || t('cash.err.generic'));
    }

    /** Fenêtre de saisie au pavé numérique intégré (pas de clavier système). fields : [{ id, label, money, text }]. */
    function openCashDialog({ title, hint, fields, extra, confirmLabel, onSubmit }) {
        document.getElementById('cashDialog')?.remove();
        const overlay = document.createElement('div');
        overlay.className = 'modal-overlay active';
        overlay.id = 'cashDialog';
        overlay.innerHTML = `
            <div class="modal-card" style="max-height:92vh; overflow-y:auto;">
                <div class="modal-header"><h3>${escapeHtml(title)}</h3></div>
                ${hint ? `<p class="text-muted" style="margin:0;">${escapeHtml(hint)}</p>` : ''}
                <div class="admin-form" style="display:flex; flex-direction:column; gap:10px;">
                    ${fields.map(f => `<label>${escapeHtml(f.label)}
                        <input type="text" id="cashF_${f.id}" ${f.text ? 'maxlength="200"' : 'inputmode="none" readonly data-pad="1" style="font-size:1.4rem;"'} value="${escapeHtml(f.value || '')}"></label>`).join('')}
                    ${extra || ''}
                    <div class="stock-keypad">${['7','8','9','4','5','6','1','2','3','.','0','⌫'].map(k => `<button type="button" data-k="${k}">${k}</button>`).join('')}</div>
                    <div style="display:flex; justify-content:flex-end; gap:10px;">
                        <button type="button" class="btn-archive" data-act="cancel">${escapeHtml(t('common.cancel'))}</button>
                        <button type="button" class="btn-primary" data-act="ok">${escapeHtml(confirmLabel)}</button>
                    </div>
                </div>
            </div>`;
        document.body.appendChild(overlay);
        let active = overlay.querySelector('[data-pad]');
        overlay.querySelectorAll('[data-pad]').forEach(el => el.addEventListener('focus', () => { active = el; }));
        overlay.querySelector('.stock-keypad').addEventListener('click', (e) => {
            const k = e.target.closest('[data-k]')?.dataset.k;
            if (!k || !active) return;
            active.value = k === '⌫' ? active.value.slice(0, -1) : (k === '.' && active.value.includes('.') ? active.value : active.value + k);
            active.dispatchEvent(new Event('input', { bubbles: true }));
        });
        overlay.addEventListener('click', async (e) => {
            const act = e.target.closest('[data-act]')?.dataset.act;
            if (act === 'cancel') { overlay.remove(); return; }
            if (act !== 'ok') return;
            const values = Object.fromEntries(fields.map(f => [f.id, overlay.querySelector(`#cashF_${f.id}`).value]));
            if (await onSubmit(values, overlay)) overlay.remove();
        });
        return overlay;
    }

    const toCents = (text) => Math.round((parseFloat(text) || 0) * 100);

    async function loadCash() {
        const body = document.getElementById('cashBody');
        if (!body) return;
        try { await ensureAuthToken(); } catch { /* verrouillé */ }
        const [cur, history] = await Promise.all([fetch('/api/cash/sessions/current'), fetch('/api/cash/sessions')]);
        cashState.session = cur.status === 200 ? await cur.json() : null;
        cashState.isManager = history.ok;
        cashState.history = history.ok ? await history.json() : [];
        renderCash();
    }

    function renderCash() {
        const body = document.getElementById('cashBody');
        const s = cashState.session;
        const card = !s
            ? `<div class="bk-card"><p class="text-muted">${escapeHtml(t('cash.no_session'))}</p><button type="button" class="btn-primary" id="cashOpen" style="min-height:56px;">${escapeHtml(t('cash.open'))}</button></div>`
            : `<div class="bk-card">
                <div class="floor-stats">
                    <div class="stat"><span>${escapeHtml(t('cash.float'))}</span><strong>${cashEur(s.openingFloatCents)}</strong></div>
                    <div class="stat"><span>${escapeHtml(t('cash.expected'))}</span><strong id="cashExpected">${cashEur(s.expectedCents)}</strong></div>
                </div>
                <div style="display:flex; gap:10px; flex-wrap:wrap; margin:12px 0;">
                    <button type="button" class="btn-archive" id="cashOut" style="min-height:56px;">${escapeHtml(t('cash.out'))}</button>
                    <button type="button" class="btn-archive" id="cashIn" style="min-height:56px;">${escapeHtml(t('cash.in'))}</button>
                    <button type="button" class="btn-primary" id="cashCount" style="min-height:56px;">${escapeHtml(t('cash.count'))}</button>
                </div>
                ${s.movements.length ? `<ul class="tk-journal">${s.movements.map(m => `<li><time>${escapeHtml(bkTime(m.createdAtUtc))}</time><b>${escapeHtml(t(m.kind === 'in' ? 'cash.in' : 'cash.out'))}</b><span>${cashEur(m.amountCents)} · ${escapeHtml(m.reason)}</span></li>`).join('')}</ul>` : ''}
            </div>`;
        const history = cashState.isManager ? `<div class="bk-card"><h3>${escapeHtml(t('cash.history'))}</h3>${cashState.history.filter(h => h.count).length
            ? `<div class="menu-table-wrap"><table class="menu-table"><thead><tr><th>${escapeHtml(t('takings.col_time'))}</th><th>${escapeHtml(t('cash.terminal'))}</th><th class="num">${escapeHtml(t('cash.expected'))}</th><th class="num">${escapeHtml(t('cash.counted'))}</th><th class="num">${escapeHtml(t('cash.variance'))}</th><th>${escapeHtml(t('cash.note'))}</th></tr></thead><tbody>${cashState.history.filter(h => h.count).map(h => `<tr><td>${escapeHtml(new Date(h.count.closedAtUtc).toLocaleString())}</td><td>${escapeHtml(h.terminalId)}</td><td class="num">${cashEur(h.count.expectedCents)}</td><td class="num">${cashEur(h.count.countedCents)}</td><td class="num${h.count.varianceCents ? ' cash-variance' : ''}">${cashEur(h.count.varianceCents)}</td><td>${escapeHtml(h.count.varianceNote || '')}</td></tr>`).join('')}</tbody></table></div>`
            : `<p class="text-muted">${escapeHtml(t('cash.history_empty'))}</p>`}</div>` : '';
        body.innerHTML = card + history;
        document.getElementById('cashOpen')?.addEventListener('click', () => openCashDialog({
            title: t('cash.open'), hint: t('cash.open_hint'), confirmLabel: t('cash.open'), fields: [{ id: 'float', label: t('cash.float'), value: '0' }],
            onSubmit: async (v) => {
                const res = await fetch('/api/cash/sessions', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ openingFloatCents: toCents(v.float) }) });
                if (!res.ok) { showToast(await cashError(res), 'error'); return false; }
                await loadCash();
                return true;
            }
        }));
        const movement = (kind) => openCashDialog({
            title: t(kind === 'in' ? 'cash.in' : 'cash.out'), hint: t('cash.reason_hint'), confirmLabel: t('stock.save'),
            fields: [{ id: 'amount', label: t('cash.amount') }, { id: 'reason', label: t('cash.reason'), text: true }],
            onSubmit: async (v) => {
                const res = await fetch(`/api/cash/sessions/${cashState.session.id}/movements`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ kind, amountCents: toCents(v.amount), reason: v.reason }) });
                if (!res.ok) { showToast(await cashError(res), 'error'); return false; }
                await loadCash();
                return true;
            }
        });
        document.getElementById('cashOut')?.addEventListener('click', () => movement('out'));
        document.getElementById('cashIn')?.addEventListener('click', () => movement('in'));
        document.getElementById('cashCount')?.addEventListener('click', openCashCount);
    }

    /** Comptage de clôture : saisie par coupures (boutons + et −) ou montant direct au pavé ; la note est demandée si le serveur l'exige. */
    function openCashCount() {
        const quantities = {};
        const extra = `<div class="cash-denoms">${CASH_DENOMINATIONS.map(d => `<div class="cash-denom" data-d="${d}"><span>${(d / 100).toFixed(2)} €</span>
            <button type="button" data-step="-1" aria-label="−">−</button><output>0</output><button type="button" data-step="1" aria-label="+">+</button></div>`).join('')}</div>
            <p><strong>${escapeHtml(t('cash.counted'))} : <span id="cashCountedTotal">0.00 €</span></strong></p>`;
        const overlay = openCashDialog({
            title: t('cash.count'), hint: t('cash.count_hint'), confirmLabel: t('cash.count_confirm'), extra,
            fields: [{ id: 'direct', label: t('cash.direct_amount') }, { id: 'note', label: t('cash.note'), text: true }],
            onSubmit: async (v) => {
                const denominations = CASH_DENOMINATIONS.filter(d => quantities[d] > 0).map(d => ({ valueCents: d, quantity: quantities[d] }));
                const counted = denominations.length ? denominations.reduce((a, d) => a + d.valueCents * d.quantity, 0) : toCents(v.direct);
                const res = await fetch(`/api/cash/sessions/${cashState.session.id}/count`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ countedCents: counted, denominations, varianceNote: v.note || null }) });
                if (!res.ok) { showToast(await cashError(res), 'error'); overlay.querySelector('#cashF_note')?.focus(); return false; }
                const r = await res.json();
                showToast(t('cash.count_result', { expected: (r.expectedCents / 100).toFixed(2), counted: (r.countedCents / 100).toFixed(2), variance: (r.varianceCents / 100).toFixed(2) }), r.varianceCents ? 'warning' : 'success');
                await loadCash();
                refreshNeeds();
                return true;
            }
        });
        const refreshTotal = () => {
            const total = CASH_DENOMINATIONS.reduce((a, d) => a + d * (quantities[d] || 0), 0);
            overlay.querySelector('#cashCountedTotal').textContent = `${(total / 100).toFixed(2)} €`;
        };
        overlay.querySelector('.cash-denoms').addEventListener('click', (e) => {
            const btn = e.target.closest('[data-step]'); if (!btn) return;
            const row = btn.closest('.cash-denom'); const d = Number(row.dataset.d);
            quantities[d] = Math.max(0, (quantities[d] || 0) + Number(btn.dataset.step));
            row.querySelector('output').textContent = quantities[d];
            refreshTotal();
        });
    }

    // ---- Alertes : seuils, liste, clôture avec note
    let alertState = { state: 'open', list: [] };
    const ALERT_UNITS = { cash_variance: 'cents', comps_total: 'cents', voids_count: 'count', discount_percent: 'percent' };

    async function loadAdminAlerts() {
        const rulesBox = document.getElementById('alertRules');
        if (!rulesBox) return;
        const [rulesRes, settingsRes] = await Promise.all([fetch('/api/alerts/rules'), fetch('/api/alerts/settings')]);
        const rules = rulesRes.ok ? await rulesRes.json() : [];
        const settings = settingsRes.ok ? await settingsRes.json() : { trendThresholdPercent: 15, cashVarianceNoteRequired: true };
        rulesBox.innerHTML = rules.map(r => `<div class="alert-rule" data-type="${escapeHtml(r.type)}" style="display:flex; align-items:center; gap:10px; padding:6px 0;">
            <label style="display:flex; align-items:center; gap:8px; flex:1; cursor:pointer;"><input type="checkbox" class="rule-on" ${r.enabled ? 'checked' : ''} style="width:18px; height:18px;"><span>${escapeHtml(t('alerts.rule_' + r.type))}</span></label>
            <input type="number" class="rule-threshold" min="0" step="any" value="${ALERT_UNITS[r.type] === 'cents' ? r.threshold / 100 : r.threshold}" style="width:100px;"> <span>${escapeHtml(t('alerts.unit_' + ALERT_UNITS[r.type]))}</span></div>`).join('');
        rulesBox.onchange = async (e) => {
            const row = e.target.closest('.alert-rule'); if (!row) return;
            const type = row.dataset.type, raw = parseFloat(row.querySelector('.rule-threshold').value) || 0;
            const res = await fetch(`/api/alerts/rules/${type}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ threshold: ALERT_UNITS[type] === 'cents' ? Math.round(raw * 100) : Math.round(raw), enabled: row.querySelector('.rule-on').checked }) });
            if (!res.ok) showToast(await cashError(res), 'error');
        };
        const note = document.getElementById('alertNoteRequired'), trend = document.getElementById('alertTrend');
        note.checked = !!settings.cashVarianceNoteRequired;
        trend.value = settings.trendThresholdPercent;
        const saveSettings = async () => {
            const res = await fetch('/api/alerts/settings', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ trendThresholdPercent: parseInt(trend.value, 10) || 15, cashVarianceNoteRequired: note.checked }) });
            if (!res.ok) showToast(await cashError(res), 'error');
        };
        note.onchange = saveSettings;
        trend.onchange = saveSettings;
        document.querySelectorAll('[data-alert-state]').forEach(b => { b.onclick = () => { alertState.state = b.dataset.alertState; loadAlertList(); }; });
        await loadAlertList();
    }

    function alertSummary(a) {
        let d = {};
        try { d = JSON.parse(a.detailJson); } catch { /* détail illisible */ }
        const who = a.operatorName || '—';
        switch (a.ruleType) {
            case 'voids_count': return t('alerts.sum_voids', { who, count: d.count, total: ((d.totalCents || 0) / 100).toFixed(2) });
            case 'discount_percent': return t('alerts.sum_discount', { who, count: d.count, percent: d.maxPercent });
            case 'comps_total': return t('alerts.sum_comps', { who, total: ((d.totalCents || 0) / 100).toFixed(2) });
            default: return t('alerts.sum_cash', { who, variance: ((d.varianceCents || 0) / 100).toFixed(2), terminal: a.terminalId });
        }
    }

    async function loadAlertList() {
        const box = document.getElementById('alertList');
        if (!box) return;
        const res = await fetch(`/api/alerts?state=${alertState.state}`);
        alertState.list = res.ok ? await res.json() : [];
        document.querySelectorAll('[data-alert-state]').forEach(b => b.classList.toggle('active', b.dataset.alertState === alertState.state));
        box.innerHTML = alertState.list.length ? alertState.list.map(a => `<div class="alert-row" data-id="${escapeHtml(a.id)}" style="padding:8px 0; border-bottom:1px solid rgb(var(--veil) / 0.08);">
            <strong>${escapeHtml(t('alerts.rule_' + a.ruleType))}</strong> <small class="text-muted">${escapeHtml(new Date(a.createdAtUtc).toLocaleString())} · ${escapeHtml(a.terminalId)}</small>
            <div>${escapeHtml(alertSummary(a))}</div>
            ${a.state === 'open' ? `<div style="display:flex; gap:8px; margin-top:6px;">${a.ruleType === 'cash_variance' ? '' : `<button type="button" class="bk-act" data-tickets>${escapeHtml(t('alerts.see_tickets'))}</button>`}<button type="button" class="bk-act" data-resolve>${escapeHtml(t('alerts.resolve'))}</button></div>`
                : `<div class="text-muted">${escapeHtml(t('alerts.note'))} : ${escapeHtml(a.resolutionNote || '')}</div>`}</div>`).join('') : `<p class="text-muted">${escapeHtml(t('alerts.none'))}</p>`;
        box.onclick = (e) => {
            const row = e.target.closest('.alert-row'); if (!row) return;
            if (e.target.closest('[data-tickets]')) { switchView('takingsView'); return; }
            if (!e.target.closest('[data-resolve]')) return;
            const alert = alertState.list.find(a => a.id === row.dataset.id);
            openCashDialog({
                title: t('alerts.resolve'), hint: alertSummary(alert), confirmLabel: t('alerts.resolve'), fields: [{ id: 'note', label: t('alerts.note'), text: true }],
                onSubmit: async (v) => {
                    const r = await fetch(`/api/alerts/${alert.id}/resolve`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ note: v.note }) });
                    if (!r.ok) { showToast(t('alerts.note_required'), 'error'); return false; }
                    await loadAlertList();
                    refreshNeeds();
                    return true;
                }
            });
        };
    }

    // ---- Tendances du jour (cartes « à surveiller ») et résumé de fin de journée
    const INSIGHT_FORMAT = {
        cumulativeTtc: (v) => `${(v / 100).toFixed(2)} €`, avgTicket: (v) => `${(v / 100).toFixed(2)} €`, perCover: (v) => `${(v / 100).toFixed(2)} €`,
        takeawayShare: (v) => `${(v / 100).toFixed(1)} %`
    };

    async function loadInsights() {
        const box = document.getElementById('insightsBox');
        if (!box) return;
        const res = await fetch(`/api/dashboard/insights?tzOffsetMinutes=${-new Date().getTimezoneOffset()}`);
        if (!res.ok) { box.innerHTML = ''; return; }
        const data = await res.json();
        if (data.insufficientData) { box.innerHTML = `<p class="text-muted" id="insightsNote">${escapeHtml(t('insights.insufficient'))}</p>`; return; }
        box.innerHTML = data.cards.length
            ? `<div class="floor-stats">${data.cards.map(c => `<div class="stat insight-card ${c.deltaPercent < 0 ? 'down' : 'up'}" data-metric="${escapeHtml(c.metric)}">
                <span>${escapeHtml(t('insights.metric_' + c.metric))}</span>
                <strong>${c.deltaPercent > 0 ? '+' : ''}${c.deltaPercent.toFixed(1)} %</strong>
                <small>${escapeHtml(INSIGHT_FORMAT[c.metric](c.currentCents))} · ${escapeHtml(t('insights.reference'))} ${escapeHtml(INSIGHT_FORMAT[c.metric](c.referenceCents))}</small></div>`).join('')}</div>`
            : `<p class="text-muted" id="insightsNote">${escapeHtml(t('insights.none'))}</p>`;
    }

    /** Résumé du dernier Z de chaque poste (totaux identiques au Z), imprimable par le navigateur. */
    async function openDailySummary() {
        document.getElementById('dailySummaryModal')?.remove();
        const devicesRes = await fetch('/api/devices');
        const devices = devicesRes.ok ? await devicesRes.json() : [];
        const own = (() => { try { return JSON.parse(localStorage.getItem('pos_device') || '{}').terminalId; } catch { return null; } })();
        const terminals = [...new Set([own, 'POS_MAIN_TERM', ...devices.map(d => d.terminalId)].filter(Boolean))];
        const tz = -new Date().getTimezoneOffset();
        const summaries = (await Promise.all(terminals.map(async term => {
            const r = await fetch(`/api/dashboard/daily-summary?terminalId=${encodeURIComponent(term)}&tzOffsetMinutes=${tz}`);
            return r.ok ? await r.json() : null;
        }))).filter(Boolean);
        const eur = (c) => `${(c / 100).toFixed(2)} €`;
        const total = summaries.reduce((a, x) => a + x.totalSalesTtcCents, 0);
        const overlay = document.createElement('div');
        overlay.className = 'modal-overlay active';
        overlay.id = 'dailySummaryModal';
        overlay.innerHTML = `
            <div class="modal-card" style="width:min(720px, 96vw); max-height:92vh; overflow-y:auto;" id="dailySummaryPrint">
                <div class="modal-header"><h3>${escapeHtml(t('summary.title'))}</h3></div>
                ${summaries.length ? `<p><strong>${escapeHtml(t('summary.consolidated'))} : ${eur(total)}</strong></p>` : `<p class="text-muted">${escapeHtml(t('summary.none'))}</p>`}
                ${summaries.map(x => `<div class="bk-card summary-terminal" data-terminal="${escapeHtml(x.terminalId)}">
                    <h4>${escapeHtml(x.terminalId)} · Z n° ${x.closureSequence} <small class="text-muted">${escapeHtml(new Date(x.closedAtUtc).toLocaleString())}</small></h4>
                    <div class="floor-stats">
                        <div class="stat"><span>${escapeHtml(t('summary.sales'))}</span><strong class="summary-ttc">${eur(x.totalSalesTtcCents)}</strong></div>
                        <div class="stat"><span>${escapeHtml(t('summary.receipts'))}</span><strong>${x.receiptCount}</strong></div>
                        <div class="stat"><span>${escapeHtml(t('summary.avg_ticket'))}</span><strong>${eur(x.averageTicketCents)}</strong></div>
                        <div class="stat"><span>${escapeHtml(t('summary.covers'))}</span><strong>${x.covers}</strong></div>
                    </div>
                    ${Object.entries(x.paymentTotalsCents).map(([m, c]) => `<div>${escapeHtml(m)} : ${eur(c)}</div>`).join('')}
                    ${x.tipsByServer.length ? `<div><strong>${escapeHtml(t('summary.tips'))}</strong> ${x.tipsByServer.map(tp => `${escapeHtml(tp.serverName)} ${eur(tp.tipsCents)}`).join(' · ')}</div>` : ''}
                    ${x.cash ? `<div>${escapeHtml(t('summary.cash'))} : ${eur(x.cash.floatCents)} → ${eur(x.cash.countedCents)} (${escapeHtml(t('cash.variance'))} ${eur(x.cash.varianceCents)})</div>` : ''}
                    <div>${escapeHtml(t('summary.open_alerts'))} : ${x.openAlerts.length}</div>
                </div>`).join('')}
                <div style="display:flex; justify-content:flex-end; gap:10px;">
                    <button type="button" class="btn-archive" data-act="close">${escapeHtml(t('common.cancel'))}</button>
                    <button type="button" class="btn-primary" data-act="print">${escapeHtml(t('summary.print'))}</button>
                </div>
            </div>`;
        document.body.appendChild(overlay);
        overlay.addEventListener('click', (e) => {
            const act = e.target.closest('[data-act]')?.dataset.act;
            if (act === 'close') overlay.remove();
            if (act === 'print') window.print();
        });
    }

    // ==================== ADMIN FORMS & TABS ====================
    function setupAdminTabs() {
        elements.adminTabBtns.forEach(btn => {
            btn.addEventListener('click', () => {
                elements.adminTabBtns.forEach(b => b.classList.remove('active'));
                elements.adminTabPanes.forEach(p => p.classList.remove('active'));
                btn.classList.add('active');
                const targetTab = btn.getAttribute('data-admin-tab');
                const targetPane = document.getElementById(targetTab);
                if (targetPane) targetPane.classList.add('active');

                if (targetTab === 'tabLayout') {
                    loadAdminGridEditor();
                } else if (targetTab === 'tabDashboard') {
                    loadFinancialDashboard('today');
                } else if (targetTab === 'tabDevices') {
                    loadAdminDevices();
                } else if (targetTab === 'tabBackup') {
                    loadAdminBackup();
                } else if (targetTab === 'tabStock') {
                    loadAdminStock();
                } else if (targetTab === 'tabAlerts') {
                    loadAdminAlerts();
                } else if (targetTab === 'tabEstablishment') {
                    loadPrintSettings();
                }
            });
        });
    }

    async function loadAdminData() {
        await Promise.all([
            loadAdminCatalog(),
            loadAdminStaff(),
            loadAdminPrinters(),
            loadAdminGridEditor(),
            loadAdminDevices(),
            loadNetworkSyncData(),
            loadFinancialDashboard('today'),
            loadAdminHappyHour(),
            loadPrintSettings()
        ]);
    }

    // ==================== FINANCIAL DASHBOARD & KPIS ====================
    let currentDashboardRange = 'today';

    function setupDashboardHandlers() {
        const filterBtns = document.querySelectorAll('.dash-filter-btn');
        filterBtns.forEach(btn => {
            btn.addEventListener('click', () => {
                filterBtns.forEach(b => b.classList.remove('active'));
                btn.classList.add('active');
                currentDashboardRange = btn.getAttribute('data-range') || 'today';
                loadFinancialDashboard(currentDashboardRange);
            });
        });

        const refreshBtn = document.getElementById('btnRefreshDashboard');
        if (refreshBtn) {
            refreshBtn.addEventListener('click', () => {
                loadFinancialDashboard(currentDashboardRange);
            });
        }
    }

    async function loadFinancialDashboard(range = 'today') {
        const now = new Date();
        let fromDate = new Date();
        let toDate = new Date();

        if (range === 'today') {
            fromDate.setHours(0, 0, 0, 0);
        } else if (range === 'yesterday') {
            fromDate.setDate(now.getDate() - 1);
            fromDate.setHours(0, 0, 0, 0);
            toDate.setDate(now.getDate() - 1);
            toDate.setHours(23, 59, 59, 999);
        } else if (range === 'week') {
            fromDate.setDate(now.getDate() - 7);
            fromDate.setHours(0, 0, 0, 0);
        } else if (range === 'month') {
            fromDate.setDate(now.getDate() - 30);
            fromDate.setHours(0, 0, 0, 0);
        }

        try {
            await ensureAuthToken();
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
            const url = `/api/dashboard/financial?from=${encodeURIComponent(fromDate.toISOString())}&to=${encodeURIComponent(toDate.toISOString())}`;
            const res = await fetch(url, { headers });
            if (!res.ok) {
                console.error('Erreur chargement dashboard financier:', res.status);
                return;
            }

            const data = await res.json();
            renderFinancialDashboard(data);
        } catch (err) {
            console.error('Erreur communication dashboard:', err);
        }
    }

    function renderFinancialDashboard(data) {
        if (!data || !data.kpis) return;

        // 1. KPIs
        const elSalesTtc = document.getElementById('kpiSalesTtc');
        const elSalesHt = document.getElementById('kpiSalesHt');
        const elAvgCover = document.getElementById('kpiAvgCover');
        const elTotalCovers = document.getElementById('kpiTotalCovers');
        const elAvgOrder = document.getElementById('kpiAvgOrder');
        const elTotalOrders = document.getElementById('kpiTotalOrders');

        if (elSalesTtc) elSalesTtc.textContent = `${data.kpis.totalSalesTtc.toFixed(2)} €`;
        if (elSalesHt) elSalesHt.textContent = t('admin.kpi_sales_ht_value', { amount: data.kpis.totalSalesHt.toFixed(2) });
        if (elAvgCover) elAvgCover.textContent = `${data.kpis.averageCoverTtc.toFixed(2)} €`;
        if (elTotalCovers) elTotalCovers.textContent = t('admin.kpi_total_covers_value', { count: data.kpis.totalCoversCount });
        if (elAvgOrder) elAvgOrder.textContent = `${data.kpis.averageOrderTtc.toFixed(2)} €`;
        if (elTotalOrders) elTotalOrders.textContent = t('admin.kpi_total_orders_value', { count: data.kpis.totalOrdersCount });

        // 2. Services
        const elServices = document.getElementById('dashServicesList');
        if (elServices) {
            if (!data.services || data.services.length === 0) {
                elServices.innerHTML = `<p class="text-muted">${t('admin.dash_no_services')}</p>`;
            } else {
                elServices.innerHTML = data.services.map(s => `
                    <div style="background:rgb(var(--veil) / 0.03); padding:12px; border-radius:8px; border:1px solid rgb(var(--veil) / 0.06);">
                        <div style="display:flex; justify-content:space-between; margin-bottom:4px;">
                            <strong>${escapeHtml(s.serviceName)}</strong>
                            <strong style="color:var(--success); direction:ltr; unicode-bidi:isolate;">${s.salesTtc.toFixed(2)} €</strong>
                        </div>
                        <div style="display:flex; justify-content:space-between; font-size:0.8rem; color:var(--text-muted);">
                            <span>${t('admin.dash_service_summary', { orders: s.ordersCount, covers: s.coversCount })}</span>
                            <span>${t('admin.dash_avg_per_cover', { amount: s.averageCoverTtc.toFixed(2) })}</span>
                        </div>
                    </div>
                `).join('');
            }
        }

        // 3. Payment Methods
        const elPayments = document.getElementById('dashPaymentsList');
        if (elPayments) {
            if (!data.paymentMethods || data.paymentMethods.length === 0) {
                elPayments.innerHTML = `<p class="text-muted">${t('admin.dash_no_payments')}</p>`;
            } else {
                elPayments.innerHTML = data.paymentMethods.map(p => `
                    <div style="background:rgb(var(--veil) / 0.03); padding:10px 12px; border-radius:8px; border:1px solid rgb(var(--veil) / 0.06);">
                        <div style="display:flex; justify-content:space-between; margin-bottom:6px; font-size:0.88rem;">
                            <span>${escapeHtml(p.methodName)} <span style="color:var(--text-muted); font-size:0.78rem;">(${p.transactionsCount} tx)</span></span>
                            <strong style="direction:ltr; unicode-bidi:isolate;">${p.totalAmount.toFixed(2)} € <span style="color:var(--primary); font-size:0.8rem;">(${p.percentageOfTotal}%)</span></strong>
                        </div>
                        <div style="background:rgb(var(--veil) / 0.08); height:6px; border-radius:3px; overflow:hidden;">
                            <div style="background:var(--primary); height:100%; width:${Math.min(100, Math.max(0, p.percentageOfTotal))}%;"></div>
                        </div>
                    </div>
                `).join('');
            }
        }

        // 4. Top Products
        const elTopProds = document.getElementById('dashTopProductsList');
        if (elTopProds) {
            if (!data.topProducts || data.topProducts.length === 0) {
                elTopProds.innerHTML = `<p class="text-muted">${t('admin.dash_no_sales')}</p>`;
            } else {
                elTopProds.innerHTML = data.topProducts.map((prod, idx) => `
                    <div style="background:rgb(var(--veil) / 0.03); padding:10px 12px; border-radius:8px; border:1px solid rgb(var(--veil) / 0.06);">
                        <div style="display:flex; justify-content:space-between; margin-bottom:4px; font-size:0.88rem;">
                            <span><strong style="color:var(--accent); margin-inline-end:6px;">#${idx + 1}</strong> ${escapeHtml(prod.productName)} <span style="color:var(--text-muted); font-size:0.8rem;">(x${prod.quantitySold})</span></span>
                            <strong style="color:var(--success); direction:ltr; unicode-bidi:isolate;">${prod.totalSalesTtc.toFixed(2)} € <span style="color:var(--text-muted); font-size:0.75rem;">(${prod.percentageOfTotal}%)</span></strong>
                        </div>
                        <div style="background:rgb(var(--veil) / 0.08); height:6px; border-radius:3px; overflow:hidden;">
                            <div style="background:var(--success); height:100%; width:${Math.min(100, Math.max(0, prod.percentageOfTotal))}%;"></div>
                        </div>
                    </div>
                `).join('');
            }
        }

        // 5. Staff Productivity
        const elStaff = document.getElementById('dashStaffList');
        if (elStaff) {
            if (!data.staffPerformance || data.staffPerformance.length === 0) {
                elStaff.innerHTML = `<p class="text-muted">${t('admin.dash_no_staff_activity')}</p>`;
            } else {
                elStaff.innerHTML = data.staffPerformance.map(s => `
                    <div style="background:rgb(var(--veil) / 0.03); padding:10px 12px; border-radius:8px; border:1px solid rgb(var(--veil) / 0.06); display:flex; justify-content:space-between; align-items:center;">
                        <div>
                            <strong>👤 ${escapeHtml(s.serverName)}</strong>
                            <div style="font-size:0.78rem; color:var(--text-muted); margin-top:2px;">${t('admin.dash_staff_summary', { tables: s.tablesServedCount, amount: s.averageTableTtc.toFixed(2) })}</div>
                        </div>
                        <div style="text-align:end;">
                            <strong style="color:var(--text-main); font-size:1.05rem; direction:ltr; unicode-bidi:isolate;">${s.totalSalesTtc.toFixed(2)} €</strong>
                        </div>
                    </div>
                `).join('');
            }
        }
    }

    async function loadAdminCatalog() {
        if (!elements.adminCatalogList) {
            elements.adminCatalogList = document.getElementById('adminCatalogList');
        }
        if (!elements.adminCatalogList) return;
        elements.adminCatalogList.innerHTML = '';
        state.products.forEach(p => {
            const row = document.createElement('div');
            row.className = 'item-list-row';
            row.innerHTML = `
                <div>
                    <strong>${escapeHtml(p.name)}</strong> ${t('admin.catalog_row_price_vat', { price: p.price.toFixed(2), rate: p.taxRatePercent })}
                    <small style="display:block;color:var(--text-muted);">${t('admin.catalog_row_station', { station: escapeHtml(p.preparationStationId || 'HOT') })}${p.isQuickKey ? ' | ' + t('admin.catalog_row_quick_key') : ''}</small>
                </div>
                <div style="display:flex; gap:6px;">
                    <button class="btn-archive btn-edit-product" data-id="${escapeHtml(p.id)}" style="background:rgb(var(--veil) / 0.2); border-color:rgb(var(--veil) / 0.4); color:var(--primary);">${t('admin.btn_edit_row')}</button>
                    <button class="btn-archive btn-del-product" data-id="${escapeHtml(p.id)}">${t('admin.btn_deactivate')}</button>
                </div>
            `;
            row.querySelector('.btn-edit-product').addEventListener('click', () => {
                document.getElementById('editProdId').value = p.id;
                document.getElementById('editProdName').value = p.name;
                const catSelect = document.getElementById('editProdCat');
                catSelect.innerHTML = state.categories.map(c => `<option value="${escapeHtml(c.id)}">${escapeHtml(c.name)}</option>`).join('');
                catSelect.value = p.categoryId;
                document.getElementById('editProdPrice').value = p.price;
                document.getElementById('editProdCost').value = p.cost ?? '';
                setSelectValue('editProdTax', String(Number(p.taxRatePercent)));
                setSelectValue('editProdStation', p.preparationStationId || '');
                document.getElementById('editProdQuickKey').checked = !!p.isQuickKey;
                renderEditAllergens(p);
                openRecipeEditor(p.id).then(() => openOptionConsumption(p));
                elements.editProductModal.classList.add('active');
            });
            row.querySelector('.btn-del-product').addEventListener('click', async () => {
                await fetch(`/api/catalog/products/${p.id}`, { method: 'DELETE' });
                showToast(t('admin.product_deactivated_toast', { name: p.name }), 'info');
                await loadCatalogData();
                await loadAdminCatalog();
            });
            elements.adminCatalogList.appendChild(row);
        });
    }

    // Rôles opérateur (enum serveur) -> clé i18n d'affichage. La valeur envoyée au serveur ne change pas.
    const OPERATOR_ROLE_LABEL_KEYS = {
        Waiter: 'admin.role_waiter',
        Cashier: 'admin.role_cashier',
        KitchenStaff: 'admin.role_kitchen_staff',
        FloorManager: 'admin.role_floor_manager',
        Admin: 'admin.role_admin'
    };
    function operatorRoleLabel(role) {
        const key = OPERATOR_ROLE_LABEL_KEYS[role];
        return key ? t(key) : role;
    }

    // Rôles appareil (enum serveur, valeurs françaises) -> clé i18n d'affichage.
    const DEVICE_ROLE_LABEL_KEYS = {
        Caisse: 'admin.device_role_caisse',
        Serveur: 'admin.device_role_serveur',
        Cuisine: 'admin.device_role_cuisine',
        BackOffice: 'admin.device_role_backoffice'
    };
    function deviceRoleLabel(role) {
        const key = DEVICE_ROLE_LABEL_KEYS[role];
        return key ? t(key) : role;
    }

    async function loadAdminStaff() {
        if (!elements.adminStaffList) elements.adminStaffList = document.getElementById('adminStaffList');
        if (!elements.adminStaffList) return;
        elements.adminStaffList.innerHTML = '';
        try {
            const res = await fetch('/api/staff/operators');
            const staff = await res.json();
            staff.forEach(s => {
                const row = document.createElement('div');
                row.className = 'item-list-row';
                row.innerHTML = `
                    <div>
                        <strong>${escapeHtml(s.name)}</strong>
                        <small style="display:block;color:var(--text-muted);">${t('admin.staff_row_role', { role: escapeHtml(operatorRoleLabel(s.role)) })}</small>
                    </div>
                    <div style="display:flex; gap:6px;">
                        <button class="btn-archive btn-edit-staff" data-id="${escapeHtml(s.id)}" style="background:rgb(var(--veil) / 0.2); border-color:rgb(var(--veil) / 0.4); color:var(--primary);">${t('admin.btn_edit_row')}</button>
                        <button class="btn-archive btn-del-staff" data-id="${escapeHtml(s.id)}">${t('admin.btn_deactivate')}</button>
                    </div>
                `;
                row.querySelector('.btn-edit-staff').addEventListener('click', () => {
                    document.getElementById('editStaffId').value = s.id;
                    document.getElementById('editStaffName').value = s.name;
                    document.getElementById('editStaffRole').value = s.role;
                    elements.editStaffModal.classList.add('active');
                });
                row.querySelector('.btn-del-staff').addEventListener('click', async () => {
                    const res = await fetch(`/api/staff/operators/${s.id}`, { method: 'DELETE' });
                    if (!res.ok) {
                        showToast(await readApiError(res, String(res.status)), 'error');
                        return;
                    }
                    showToast(t('admin.staff_deactivated_toast', { name: s.name }), 'info');
                    await loadAdminStaff();
                });
                elements.adminStaffList.appendChild(row);
            });
        } catch (err) {
            console.error('Erreur chargement serveurs:', err);
        }
    }

    async function loadPrintSettings() {
        try {
            await ensureAuthToken();
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
            const res = await fetch('/api/settings', { headers });
            if (!res.ok) return;
            const s = await res.json();
            const rl = document.getElementById('settingsReceiptLanguage');
            if (rl && s.receiptLanguage) rl.value = s.receiptLanguage;
            const kl = document.getElementById('settingsKitchenLanguage');
            if (kl && s.kitchenTicketLanguage) kl.value = s.kitchenTicketLanguage;

            const cn = document.getElementById('settingsCompanyName');
            if (cn) cn.value = s.companyName || '';
            const al = document.getElementById('settingsAddressLines');
            if (al) al.value = s.addressLines || '';
            const si = document.getElementById('settingsSiret');
            if (si) si.value = s.siret || '';
            const vn = document.getElementById('settingsVatNumber');
            if (vn) vn.value = s.vatNumber || '';
            const cr = document.getElementById('settingsCertificateNumber');
            if (cr) cr.value = s.certificateNumber || '';
            const sm = document.getElementById('settingsFiscalYearMonth');
            if (sm) sm.value = String(s.fiscalYearStartMonth || 1);
            const sd = document.getElementById('settingsFiscalYearDay');
            if (sd) sd.value = s.fiscalYearStartDay || 1;

            updateFiscalCertificateBadge(s.certificateNumber);
        } catch (err) {
            console.error('Erreur chargement réglages:', err);
        }
    }

    function updateFiscalCertificateBadge(certNumber) {
        const el = document.getElementById('fiscalCertBadge');
        if (!el) return;
        if (certNumber && certNumber.trim()) {
            el.innerHTML = `<span style="display:inline-block; padding:4px 10px; border-radius:999px; background:rgba(47,125,79,0.2); color:var(--success); font-weight:600; font-size:0.82rem;">✅ ${t('fiscal.cert_label')}: ${escapeHtml(certNumber.trim())}</span>`;
        } else {
            el.innerHTML = `<span style="display:inline-block; padding:4px 10px; border-radius:999px; background:rgba(185,119,14,0.2); color:var(--accent); font-weight:600; font-size:0.82rem;">⏳ ${t('fiscal.cert_pending')}</span>`;
        }
    }

    async function saveEstablishmentSettings(e) {
        if (e) e.preventDefault();
        try {
            await ensureAuthToken();
            const headers = { 'Content-Type': 'application/json' };
            if (state.token) headers['Authorization'] = `Bearer ${state.token}`;
            const payload = {
                companyName: document.getElementById('settingsCompanyName')?.value?.trim() || null,
                addressLines: document.getElementById('settingsAddressLines')?.value?.trim() || null,
                siret: document.getElementById('settingsSiret')?.value?.trim() || null,
                vatNumber: document.getElementById('settingsVatNumber')?.value?.trim() || null,
                certificateNumber: document.getElementById('settingsCertificateNumber')?.value?.trim() ?? null, // "" efface, null = inchangé
                fiscalYearStartMonth: parseInt(document.getElementById('settingsFiscalYearMonth')?.value, 10) || null,
                fiscalYearStartDay: parseInt(document.getElementById('settingsFiscalYearDay')?.value, 10) || null
            };
            const res = await fetch('/api/settings', {
                method: 'PUT',
                headers,
                body: JSON.stringify(payload)
            });
            if (res.ok) {
                showToast(t('admin.settings_saved'), 'success');
                await loadPrintSettings();
            } else {
                const errData = await res.json().catch(() => ({}));
                showToast(errData.message || t('admin.settings_error'), 'error');
            }
        } catch (err) {
            console.error('Erreur sauvegarde identité:', err);
            showToast(t('admin.settings_error'), 'error');
        }
    }

    async function savePrintSettings() {
        await ensureAuthToken();
        const headers = { 'Content-Type': 'application/json' };
        if (state.token) headers['Authorization'] = `Bearer ${state.token}`;
        const res = await fetch('/api/settings', {
            method: 'PUT', headers,
            body: JSON.stringify({
                receiptLanguage: document.getElementById('settingsReceiptLanguage').value,
                kitchenTicketLanguage: document.getElementById('settingsKitchenLanguage').value
            })
        });
        showToast(res.ok ? t('admin.settings_saved') : await readApiError(res, t('admin.settings_error')), res.ok ? 'success' : 'error');
    }

    async function togglePrinterJobs(row, pr) {
        const existing = row.nextElementSibling;
        if (existing?.classList.contains('printer-jobs')) { existing.remove(); return; }
        const res = await fetch(`/api/printers/${pr.id}/jobs`);
        if (!res.ok) return;
        const jobs = (await res.json()).filter(j => j.status === 'Failed' || j.status === 'Pending');
        const kinds = {
            pickupvoucher: t('admin.print_job_kind_pickupvoucher'),
            receipt: t('admin.print_job_kind_receipt'),
            kitchenticket: t('admin.print_job_kind_kitchenticket'),
            report: t('admin.print_job_kind_report')
        };
        const box = document.createElement('div');
        box.className = 'printer-jobs';
        box.innerHTML = jobs.map(j => `
            <div class="item-list-row" data-job-id="${escapeHtml(j.id)}">
                <div>
                    ${kinds[String(j.kind).toLowerCase()] || escapeHtml(j.kind)} · ${new Date(j.createdAtUtc).toLocaleTimeString(window.i18n.locale, { hour: '2-digit', minute: '2-digit' })}
                    ${j.lastError ? `<small style="display:block;color:var(--danger);">${escapeHtml(j.lastError)}</small>` : ''}
                </div>
                <button type="button" class="btn-archive btn-print-job-action" data-action="${j.status === 'Failed' ? 'retry' : 'cancel'}">${j.status === 'Failed' ? t('admin.print_job_retry') : t('admin.print_job_cancel')}</button>
            </div>`).join('');
        box.querySelectorAll('.btn-print-job-action').forEach(btn => btn.addEventListener('click', async () => {
            const id = btn.closest('[data-job-id]').dataset.jobId;
            const r = await fetch(`/api/print-jobs/${id}/${btn.dataset.action}`, { method: 'POST' });
            showToast(r.ok ? btn.textContent : await readApiError(r, String(r.status)), r.ok ? 'success' : 'error');
            await loadAdminPrinters();
        }));
        row.after(box);
    }

    async function loadAdminPrinters() {
        if (!elements.adminPrintersList) elements.adminPrintersList = document.getElementById('adminPrintersList');
        if (!elements.adminPrintersList) return;
        elements.adminPrintersList.innerHTML = '';
        loadPrintSettings();
        try {
            const res = await fetch('/api/printers');
            state.printers = await res.json();
            const statusRes = await fetch('/api/printers/status');
            const statuses = statusRes.ok ? await statusRes.json() : [];
            state.printers.forEach(pr => {
                const st = statuses.find(s => s.printerId === pr.id);
                const status = !st || st.isOnline === null ? t('admin.printer_status_unknown')
                    : st.isOnline ? t('admin.printer_status_online')
                    : t('admin.printer_status_offline_since', { time: new Date(st.sinceUtc).toLocaleTimeString(window.i18n.locale, { hour: '2-digit', minute: '2-digit' }) });
                const pending = st?.pendingCount ? ' · ' + t('admin.printer_pending', { count: st.pendingCount }) : '';
                const hasJobs = (st?.pendingCount || 0) + (st?.failedCount || 0) > 0;
                const row = document.createElement('div');
                row.className = 'item-list-row';
                row.innerHTML = `
                    <div>
                        <strong>${escapeHtml(pr.name)}</strong> (${escapeHtml(pr.ipAddress)}:${escapeHtml(pr.port)})${pr.textMode ? ` · ${t('admin.printer_text_mode_badge')}` : ''}${pr.isActive === false ? ` <span style="color:var(--danger);">${t('admin.printer_row_inactive_suffix')}</span>` : ''}
                        <span class="printer-status">${status}${pending}</span>
                        <small style="display:block;color:var(--text-muted);">${t('admin.printer_row_meta', { stations: escapeHtml((pr.assignedStationIds || []).join(', ') || '—'), drawer: pr.openCashDrawerOnReceipt ? t('common.yes') : t('common.no') })}</small>
                    </div>
                    <div style="display:flex; gap:6px;">
                        ${hasJobs ? `<button class="btn-archive btn-printer-jobs" data-id="${escapeHtml(pr.id)}">${t('admin.printer_jobs_btn')}</button>` : ''}
                        <button class="btn-archive btn-edit-printer" data-id="${escapeHtml(pr.id)}" style="background:rgb(var(--veil) / 0.2); border-color:rgb(var(--veil) / 0.4); color:var(--primary);">${t('admin.btn_edit_row')}</button>
                        <button class="btn-archive btn-del-printer" data-id="${escapeHtml(pr.id)}">${pr.isActive === false ? t('admin.btn_reactivate') : t('admin.btn_deactivate')}</button>
                    </div>
                `;
                row.querySelector('.btn-printer-jobs')?.addEventListener('click', () => togglePrinterJobs(row, pr));
                row.querySelector('.btn-edit-printer').addEventListener('click', () => {
                    document.getElementById('editPrinterId').value = pr.id;
                    document.getElementById('editPrinterName').value = pr.name;
                    document.getElementById('editPrinterIp').value = pr.ipAddress;
                    document.getElementById('editPrinterPort').value = pr.port;
                    document.getElementById('editPrinterDrawer').checked = !!pr.openCashDrawerOnReceipt;
                    document.getElementById('editPrinterTextMode').checked = !!pr.textMode;
                    elements.editPrinterModal.classList.add('active');
                });
                row.querySelector('.btn-del-printer').addEventListener('click', async () => {
                    // L'API n'expose pas de suppression : on (dés)active l'imprimante via PUT.
                    const activate = pr.isActive === false;
                    const res = await savePrinter(pr.id, { ...printerToUpdatePayload(pr), isActive: activate });
                    if (res.ok) {
                        showToast(activate ? t('admin.printer_reactivated_toast', { name: pr.name }) : t('admin.printer_deactivated_toast', { name: pr.name }), 'info');
                        await loadAdminPrinters();
                    }
                });
                elements.adminPrintersList.appendChild(row);
            });
        } catch (err) {
            console.error('Erreur chargement imprimantes:', err);
        }
    }

    // ==================== HAPPY HOUR MULTI-SELECT (Feature 020) ====================
    const hhAdminState = {
        schedules: [],
        selectedScheduleId: null,
        activeSubtab: 'hhSubtabArticles',
        selectedArticleIds: new Set(),
        selectedFamilyIds: new Set(),
        selectedActiveRuleIds: new Set(),
        articleFilterCatId: null,
        articleSearchQuery: '',
        priceMode: 'FixedPrice' // 'FixedPrice' or 'PercentageDiscount'
    };

    async function loadAdminHappyHour() {
        const selectSched = document.getElementById('selectHhActiveSchedule');
        const listAllSched = document.getElementById('adminHappyHourList');
        if (!selectSched && !listAllSched) return;

        try {
            const res = await fetch('/api/happy-hour/schedules');
            if (res.ok) {
                hhAdminState.schedules = await res.json() || [];
                
                // Populate schedule select dropdown
                if (selectSched) {
                    if (hhAdminState.schedules.length === 0) {
                        selectSched.innerHTML = `<option value="">${t('admin.hh_no_schedule_option')}</option>`;
                        hhAdminState.selectedScheduleId = null;
                    } else {
                        selectSched.innerHTML = hhAdminState.schedules.map(s => 
                            `<option value="${escapeHtml(s.id)}" ${s.id === hhAdminState.selectedScheduleId ? 'selected' : ''}>${escapeHtml(s.name)} (${escapeHtml(s.startTime)} - ${escapeHtml(s.endTime)})</option>`
                        ).join('');
                        if (!hhAdminState.selectedScheduleId || !hhAdminState.schedules.some(s => s.id === hhAdminState.selectedScheduleId)) {
                            hhAdminState.selectedScheduleId = hhAdminState.schedules[0].id;
                        }
                    }
                }

                // Render all sub-sections
                renderHhArticleFilters();
                renderHhArticlesGrid();
                renderHhFamiliesGrid();
                renderHhActiveRules();
                renderHhAllSchedulesList();
            }
        } catch (err) {
            console.error('Erreur chargement plannings Happy Hour:', err);
        }
    }

    function renderHhArticleFilters() {
        const container = document.getElementById('hhArticleCategoryFilters');
        if (!container) return;

        let html = `<button type="button" class="hh-pill-filter ${hhAdminState.articleFilterCatId === null ? 'active' : ''}" data-cat-id="all">${t('admin.hh_all_categories')}</button>`;
        if (state.categories) {
            html += state.categories.map(c => 
                `<button type="button" class="hh-pill-filter ${hhAdminState.articleFilterCatId === c.id ? 'active' : ''}" data-cat-id="${escapeHtml(c.id)}">${escapeHtml(c.name)}</button>`
            ).join('');
        }
        container.innerHTML = html;

        container.querySelectorAll('.hh-pill-filter').forEach(btn => {
            btn.addEventListener('click', () => {
                const catId = btn.getAttribute('data-cat-id');
                hhAdminState.articleFilterCatId = catId === 'all' ? null : catId;
                renderHhArticleFilters();
                renderHhArticlesGrid();
            });
        });
    }

    function renderHhArticlesGrid() {
        const grid = document.getElementById('hhArticlesGrid');
        const countSpan = document.getElementById('hhSelectedArticlesCount');
        if (!grid) return;

        let filtered = state.products || [];
        if (hhAdminState.articleFilterCatId) {
            filtered = filtered.filter(p => p.categoryId === hhAdminState.articleFilterCatId);
        }
        if (hhAdminState.articleSearchQuery.trim()) {
            const q = hhAdminState.articleSearchQuery.toLowerCase().trim();
            filtered = filtered.filter(p => p.name.toLowerCase().includes(q));
        }

        if (countSpan) {
            countSpan.textContent = hhAdminState.selectedArticleIds.size;
        }

        if (filtered.length === 0) {
            grid.innerHTML = `<p class="text-muted" style="grid-column:1/-1; padding:20px; text-align:center;">${t('admin.hh_no_articles_found')}</p>`;
            return;
        }

        grid.innerHTML = filtered.map(p => {
            const isChecked = hhAdminState.selectedArticleIds.has(p.id);
            return `
                <div class="hh-select-card ${isChecked ? 'selected' : ''}" data-prod-id="${escapeHtml(p.id)}">
                    <input type="checkbox" ${isChecked ? 'checked' : ''} data-prod-id="${escapeHtml(p.id)}">
                    <div class="hh-select-card-info">
                        <div class="hh-select-card-title">${escapeHtml(p.name)}</div>
                        <div class="hh-select-card-sub">${t('admin.hh_std_price', { price: p.price.toFixed(2) })}</div>
                    </div>
                </div>
            `;
        }).join('');

        grid.querySelectorAll('.hh-select-card').forEach(card => {
            card.addEventListener('click', (e) => {
                const prodId = card.getAttribute('data-prod-id');
                const cb = card.querySelector('input[type="checkbox"]');
                if (e.target !== cb) {
                    cb.checked = !cb.checked;
                }
                if (cb.checked) {
                    hhAdminState.selectedArticleIds.add(prodId);
                    card.classList.add('selected');
                } else {
                    hhAdminState.selectedArticleIds.delete(prodId);
                    card.classList.remove('selected');
                }
                if (countSpan) countSpan.textContent = hhAdminState.selectedArticleIds.size;
            });
        });
    }

    function renderHhFamiliesGrid() {
        const grid = document.getElementById('hhFamiliesGrid');
        const countSpan = document.getElementById('hhSelectedFamiliesCount');
        if (!grid) return;

        if (countSpan) {
            countSpan.textContent = hhAdminState.selectedFamilyIds.size;
        }

        const cats = state.categories || [];
        if (cats.length === 0) {
            grid.innerHTML = `<p class="text-muted" style="grid-column:1/-1; padding:20px; text-align:center;">${t('admin.hh_no_families_defined')}</p>`;
            return;
        }

        grid.innerHTML = cats.map(c => {
            const isChecked = hhAdminState.selectedFamilyIds.has(c.id);
            const prodsInCat = (state.products || []).filter(p => p.categoryId === c.id);
            return `
                <div class="hh-select-card ${isChecked ? 'selected' : ''}" data-cat-id="${escapeHtml(c.id)}">
                    <input type="checkbox" ${isChecked ? 'checked' : ''} data-cat-id="${escapeHtml(c.id)}">
                    <div class="hh-select-card-info">
                        <div class="hh-select-card-title">${escapeHtml(c.name)}</div>
                        <div class="hh-select-card-sub">${t('admin.hh_products_included_count', { count: prodsInCat.length })}</div>
                    </div>
                </div>
            `;
        }).join('');

        grid.querySelectorAll('.hh-select-card').forEach(card => {
            card.addEventListener('click', (e) => {
                const catId = card.getAttribute('data-cat-id');
                const cb = card.querySelector('input[type="checkbox"]');
                if (e.target !== cb) {
                    cb.checked = !cb.checked;
                }
                if (cb.checked) {
                    hhAdminState.selectedFamilyIds.add(catId);
                    card.classList.add('selected');
                } else {
                    hhAdminState.selectedFamilyIds.delete(catId);
                    card.classList.remove('selected');
                }
                if (countSpan) countSpan.textContent = hhAdminState.selectedFamilyIds.size;
            });
        });
    }

    function renderHhActiveRules() {
        const catList = document.getElementById('hhActiveCategoryRulesList');
        const prodList = document.getElementById('hhActiveProductRulesList');
        const badge = document.getElementById('hhRulesCountBadge');
        if (!catList || !prodList) return;

        const currentSched = hhAdminState.schedules.find(s => s.id === hhAdminState.selectedScheduleId);
        const rules = currentSched ? (currentSched.priceRules || []) : [];
        if (badge) badge.textContent = rules.length;

        const catRules = rules.filter(r => r.targetType === 1 || r.targetType === 'Category');
        const prodRules = rules.filter(r => r.targetType === 0 || r.targetType === 'Product');

        if (catRules.length === 0) {
            catList.innerHTML = `<p class="text-muted" style="font-size:0.85rem;">${t('admin.hh_no_category_rules')}</p>`;
        } else {
            catList.innerHTML = catRules.map(r => `
                <div class="hh-active-rule-item">
                    <div style="display:flex; align-items:center; gap:10px;">
                        <input type="checkbox" class="cb-active-rule" data-rule-id="${escapeHtml(r.id)}" ${hhAdminState.selectedActiveRuleIds.has(r.id) ? 'checked' : ''}>
                        <div>
                            <strong>🏷️ ${r.targetName ? escapeHtml(r.targetName) : t('admin.hh_category_fallback_name')}</strong>
                            <span style="color:var(--accent); margin-inline-start:6px; font-weight:bold;">-${r.discountPercent}%</span>
                        </div>
                    </div>
                    <button type="button" class="btn-archive btn-del-single-rule" data-rule-id="${escapeHtml(r.id)}" style="color:var(--danger); border-color:rgba(212,70,42,0.3); padding:4px 8px; font-size:0.8rem;">🗑️</button>
                </div>
            `).join('');
        }

        if (prodRules.length === 0) {
            prodList.innerHTML = `<p class="text-muted" style="font-size:0.85rem;">${t('admin.hh_no_product_rules')}</p>`;
        } else {
            prodList.innerHTML = prodRules.map(r => `
                <div class="hh-active-rule-item">
                    <div style="display:flex; align-items:center; gap:10px;">
                        <input type="checkbox" class="cb-active-rule" data-rule-id="${escapeHtml(r.id)}" ${hhAdminState.selectedActiveRuleIds.has(r.id) ? 'checked' : ''}>
                        <div>
                            <strong>🍺 ${r.targetName ? escapeHtml(r.targetName) : t('admin.hh_product_fallback_name')}</strong>
                            <span style="color:var(--primary); margin-inline-start:6px; font-weight:bold;">${r.fixedPrice ? r.fixedPrice.toFixed(2) + ' €' : '-' + r.discountPercent + '%'}</span>
                        </div>
                    </div>
                    <button type="button" class="btn-archive btn-del-single-rule" data-rule-id="${escapeHtml(r.id)}" style="color:var(--danger); border-color:rgba(212,70,42,0.3); padding:4px 8px; font-size:0.8rem;">🗑️</button>
                </div>
            `).join('');
        }

        // Attach checkbox change handlers
        document.querySelectorAll('.cb-active-rule').forEach(cb => {
            cb.addEventListener('change', () => {
                const rId = cb.getAttribute('data-rule-id');
                if (cb.checked) hhAdminState.selectedActiveRuleIds.add(rId);
                else hhAdminState.selectedActiveRuleIds.delete(rId);
            });
        });

        // Attach single delete handlers
        document.querySelectorAll('.btn-del-single-rule').forEach(btn => {
            btn.addEventListener('click', async () => {
                const ruleId = btn.getAttribute('data-rule-id');
                await deleteRulesBatch([ruleId]);
            });
        });
    }

    function renderHhAllSchedulesList() {
        const listEl = document.getElementById('adminHappyHourList');
        if (!listEl) return;

        if (hhAdminState.schedules.length === 0) {
            listEl.innerHTML = `<p class="text-muted">${t('admin.hh_no_schedules_configured')}</p>`;
            return;
        }

        listEl.innerHTML = hhAdminState.schedules.map(s => {
            const daysMap = [t('admin.day_sun'), t('admin.day_mon'), t('admin.day_tue'), t('admin.day_wed'), t('admin.day_thu'), t('admin.day_fri'), t('admin.day_sat')];
            const dayLabels = (s.daysOfWeek || []).map(d => daysMap[d] || d).join(', ');
            const rulesCount = (s.priceRules || []).length;
            const isSelected = s.id === hhAdminState.selectedScheduleId;

            return `
                <div style="background:rgb(var(--veil) / 0.03); padding:12px; border-radius:8px; border:1px solid ${isSelected ? 'var(--primary)' : 'rgb(var(--veil) / 0.06)'}; display:flex; justify-content:space-between; align-items:center;">
                    <div>
                        <strong>🍻 ${escapeHtml(s.name)}</strong>
                        <span style="font-size:0.75rem; color:var(--accent); margin-inline-start:6px;">${escapeHtml(s.startTime)} - ${escapeHtml(s.endTime)}</span>
                        <span style="font-size:0.72rem; background:rgb(var(--veil) / 0.2); color:var(--primary); border:1px solid rgb(var(--veil) / 0.3); padding:2px 6px; border-radius:10px; margin-inline-start:6px;">${t('admin.hh_priority_value', { value: s.priority || 1 })}</span>
                        <div style="font-size:0.8rem; color:var(--text-muted); margin-top:2px;">${t('admin.hh_days_value', { days: escapeHtml(dayLabels) })} ${s.appliesToTakeaway ? t('admin.hh_takeaway_included') : t('admin.hh_dine_in_only')}</div>
                        <div style="font-size:0.78rem; color:var(--primary); margin-top:2px;">${t('admin.hh_rules_configured_count', { count: rulesCount })}</div>
                    </div>
                    <div style="display:flex; gap:8px;">
                        <button class="btn-primary btn-select-hh-sched" data-id="${escapeHtml(s.id)}" style="padding:6px 12px; font-size:0.8rem;">${t('admin.hh_manage_pricing')}</button>
                        <button class="btn-archive btn-del-hh-sched" data-id="${escapeHtml(s.id)}" style="color:var(--danger); border-color:rgba(212,70,42,0.3); padding:6px 10px; font-size:0.8rem;">🗑️</button>
                    </div>
                </div>
            `;
        }).join('');

        listEl.querySelectorAll('.btn-select-hh-sched').forEach(btn => {
            btn.addEventListener('click', () => {
                const sId = btn.getAttribute('data-id');
                hhAdminState.selectedScheduleId = sId;
                const select = document.getElementById('selectHhActiveSchedule');
                if (select) select.value = sId;
                switchHhSubtab('hhSubtabArticles');
                renderHhActiveRules();
            });
        });

        listEl.querySelectorAll('.btn-del-hh-sched').forEach(btn => {
            btn.addEventListener('click', async () => {
                const schedId = btn.getAttribute('data-id');
                await fetch(`/api/happy-hour/schedules/${schedId}`, { method: 'DELETE' });
                showToast(t('admin.hh_schedule_deleted_toast'), 'info');
                await loadAdminHappyHour();
                await checkHappyHourStatus();
            });
        });
    }

    function switchHhSubtab(subtabId) {
        hhAdminState.activeSubtab = subtabId;
        document.querySelectorAll('.hh-subtab-btn').forEach(btn => {
            btn.classList.toggle('active', btn.getAttribute('data-hh-subtab') === subtabId);
        });
        document.querySelectorAll('.hh-subtab-pane').forEach(pane => {
            pane.style.display = pane.id === subtabId ? 'block' : 'none';
        });
    }

    async function applyBatchArticles() {
        if (!hhAdminState.selectedScheduleId) {
            showToast(t('admin.hh_select_schedule_first_warning'), 'warning');
            return;
        }
        if (hhAdminState.selectedArticleIds.size === 0) {
            showToast(t('admin.hh_select_article_warning'), 'warning');
            return;
        }

        const valInput = document.getElementById('inputHhBatchValue');
        const value = parseFloat(valInput ? valInput.value : 0);
        if (isNaN(value) || value <= 0) {
            showToast(t('admin.hh_invalid_price_error'), 'error');
            return;
        }

        const isFixed = hhAdminState.priceMode === 'FixedPrice';
        const payload = {
            targetType: 0, // Product = 0
            targetIds: Array.from(hhAdminState.selectedArticleIds),
            pricingMode: isFixed ? 0 : 1, // FixedPrice = 0, PercentageDiscount = 1
            fixedPrice: isFixed ? value : null,
            discountPercent: isFixed ? null : value
        };

        try {
            const res = await fetch(`/api/happy-hour/schedules/${hhAdminState.selectedScheduleId}/rules/batch`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });

            if (res.ok) {
                const data = await res.json();
                showToast(t('admin.hh_rules_applied_toast', { count: data.appliedCount || payload.targetIds.length }), 'success');
                hhAdminState.selectedArticleIds.clear();
                await loadAdminHappyHour();
                await checkHappyHourStatus();
            } else {
                const err = await res.json().catch(() => ({}));
                showToast(err.message || t('admin.hh_batch_apply_error'), 'error');
            }
        } catch (err) {
            console.error('Erreur batch rules articles:', err);
            showToast(t('admin.hh_save_network_error'), 'error');
        }
    }

    async function applyBatchFamilies() {
        if (!hhAdminState.selectedScheduleId) {
            showToast(t('admin.hh_select_schedule_first_warning'), 'warning');
            return;
        }
        if (hhAdminState.selectedFamilyIds.size === 0) {
            showToast(t('admin.hh_select_family_warning'), 'warning');
            return;
        }

        const discountInput = document.getElementById('inputHhFamilyDiscount');
        const discount = parseFloat(discountInput ? discountInput.value : 0);
        if (isNaN(discount) || discount <= 0 || discount > 100) {
            showToast(t('admin.hh_discount_range_error'), 'error');
            return;
        }

        const payload = {
            targetType: 1, // Category = 1
            targetIds: Array.from(hhAdminState.selectedFamilyIds),
            pricingMode: 1, // PercentageDiscount = 1
            fixedPrice: null,
            discountPercent: discount
        };

        try {
            const res = await fetch(`/api/happy-hour/schedules/${hhAdminState.selectedScheduleId}/rules/batch`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });

            if (res.ok) {
                const data = await res.json();
                showToast(t('admin.hh_families_configured_toast', { count: data.appliedRulesCount || payload.targetIds.length, discount }), 'success');
                hhAdminState.selectedFamilyIds.clear();
                await loadAdminHappyHour();
                await checkHappyHourStatus();
            } else {
                const err = await res.json().catch(() => ({}));
                showToast(err.message || t('admin.hh_batch_families_error'), 'error');
            }
        } catch (err) {
            console.error('Erreur batch rules familles:', err);
            showToast(t('admin.hh_save_network_error'), 'error');
        }
    }

    async function deleteRulesBatch(ruleIds) {
        if (!hhAdminState.selectedScheduleId) return;
        if (!ruleIds || ruleIds.length === 0) {
            showToast(t('admin.hh_no_rule_selected_warning'), 'warning');
            return;
        }

        try {
            const res = await fetch(`/api/happy-hour/schedules/${hhAdminState.selectedScheduleId}/rules/batch`, {
                method: 'DELETE',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ ruleIds })
            });

            if (res.ok) {
                showToast(t('admin.hh_rules_deleted_toast', { count: ruleIds.length }), 'info');
                ruleIds.forEach(id => hhAdminState.selectedActiveRuleIds.delete(id));
                await loadAdminHappyHour();
                await checkHappyHourStatus();
            } else {
                showToast(t('admin.hh_delete_rules_error'), 'error');
            }
        } catch (err) {
            console.error('Erreur suppression lot règles:', err);
            showToast(t('admin.hh_delete_rules_network_error'), 'error');
        }
    }

    function setupForms() {
        // Schedule Selection Dropdown
        const selectSched = document.getElementById('selectHhActiveSchedule');
        if (selectSched) {
            selectSched.addEventListener('change', () => {
                hhAdminState.selectedScheduleId = selectSched.value;
                renderHhActiveRules();
                renderHhAllSchedulesList();
            });
        }

        // Toggle New Schedule Form Collapsible
        const btnToggleForm = document.getElementById('btnToggleNewScheduleForm');
        const containerForm = document.getElementById('containerNewScheduleForm');
        const btnCancelNewSched = document.getElementById('btnCancelNewSchedule');
        if (btnToggleForm && containerForm) {
            btnToggleForm.addEventListener('click', () => {
                containerForm.style.display = containerForm.style.display === 'none' ? 'block' : 'none';
            });
            if (btnCancelNewSched) {
                btnCancelNewSched.addEventListener('click', () => {
                    containerForm.style.display = 'none';
                });
            }
        }

        // Subtabs Navigation
        document.querySelectorAll('.hh-subtab-btn').forEach(btn => {
            btn.addEventListener('click', () => {
                const subtab = btn.getAttribute('data-hh-subtab');
                switchHhSubtab(subtab);
            });
        });

        // Search Filter for Articles
        const inputSearch = document.getElementById('inputHhArticleSearch');
        if (inputSearch) {
            inputSearch.addEventListener('input', (e) => {
                hhAdminState.articleSearchQuery = e.target.value;
                renderHhArticlesGrid();
            });
        }

        // Articles Select All / Deselect All
        const btnSelectAllArticles = document.getElementById('btnHhSelectAllArticles');
        const btnDeselectAllArticles = document.getElementById('btnHhDeselectAllArticles');
        if (btnSelectAllArticles) {
            btnSelectAllArticles.addEventListener('click', () => {
                let filtered = state.products || [];
                if (hhAdminState.articleFilterCatId) {
                    filtered = filtered.filter(p => p.categoryId === hhAdminState.articleFilterCatId);
                }
                if (hhAdminState.articleSearchQuery.trim()) {
                    const q = hhAdminState.articleSearchQuery.toLowerCase().trim();
                    filtered = filtered.filter(p => p.name.toLowerCase().includes(q));
                }
                filtered.forEach(p => hhAdminState.selectedArticleIds.add(p.id));
                renderHhArticlesGrid();
            });
        }
        if (btnDeselectAllArticles) {
            btnDeselectAllArticles.addEventListener('click', () => {
                hhAdminState.selectedArticleIds.clear();
                renderHhArticlesGrid();
            });
        }

        // Families Select All / Deselect All
        const btnSelectAllFamilies = document.getElementById('btnHhSelectAllFamilies');
        const btnDeselectAllFamilies = document.getElementById('btnHhDeselectAllFamilies');
        if (btnSelectAllFamilies) {
            btnSelectAllFamilies.addEventListener('click', () => {
                (state.categories || []).forEach(c => hhAdminState.selectedFamilyIds.add(c.id));
                renderHhFamiliesGrid();
            });
        }
        if (btnDeselectAllFamilies) {
            btnDeselectAllFamilies.addEventListener('click', () => {
                hhAdminState.selectedFamilyIds.clear();
                renderHhFamiliesGrid();
            });
        }

        // Articles Price Mode Toggle (Fixed vs Discount)
        const btnFixed = document.getElementById('btnHhModeFixed');
        const btnPercent = document.getElementById('btnHhModePercent');
        const valUnit = document.getElementById('hhBatchValueUnit');
        const valInput = document.getElementById('inputHhBatchValue');
        if (btnFixed && btnPercent) {
            btnFixed.addEventListener('click', () => {
                hhAdminState.priceMode = 'FixedPrice';
                btnFixed.classList.add('active');
                btnPercent.classList.remove('active');
                if (valUnit) valUnit.textContent = '€';
                if (valInput) { valInput.value = '5.00'; valInput.step = '0.10'; }
            });
            btnPercent.addEventListener('click', () => {
                hhAdminState.priceMode = 'PercentageDiscount';
                btnPercent.classList.add('active');
                btnFixed.classList.remove('active');
                if (valUnit) valUnit.textContent = '%';
                if (valInput) { valInput.value = '25'; valInput.step = '1'; }
            });
        }

        // Batch Apply Buttons
        const btnApplyArticles = document.getElementById('btnApplyBatchArticles');
        if (btnApplyArticles) {
            btnApplyArticles.addEventListener('click', applyBatchArticles);
        }
        const btnApplyFamilies = document.getElementById('btnApplyBatchFamilies');
        if (btnApplyFamilies) {
            btnApplyFamilies.addEventListener('click', applyBatchFamilies);
        }

        // Active Rules Select All & Batch Delete
        const btnSelectAllActive = document.getElementById('btnHhSelectAllActiveRules');
        const btnDeleteSelected = document.getElementById('btnDeleteSelectedRules');
        if (btnSelectAllActive) {
            btnSelectAllActive.addEventListener('click', () => {
                const currentSched = hhAdminState.schedules.find(s => s.id === hhAdminState.selectedScheduleId);
                const rules = currentSched ? (currentSched.priceRules || []) : [];
                rules.forEach(r => hhAdminState.selectedActiveRuleIds.add(r.id));
                renderHhActiveRules();
            });
        }
        if (btnDeleteSelected) {
            btnDeleteSelected.addEventListener('click', async () => {
                if (hhAdminState.selectedActiveRuleIds.size === 0) {
                    showToast(t('admin.hh_check_rule_warning'), 'warning');
                    return;
                }
                await deleteRulesBatch(Array.from(hhAdminState.selectedActiveRuleIds));
            });
        }

        // Happy Hour Add Schedule Form
        const formHh = document.getElementById('formAddHappyHourSchedule');
        if (formHh) {
            formHh.addEventListener('submit', async (e) => {
                e.preventDefault();
                const name = document.getElementById('inputHhScheduleName').value.trim();
                const startTime = document.getElementById('inputHhStartTime').value;
                const endTime = document.getElementById('inputHhEndTime').value;
                const takeaway = document.getElementById('checkHhTakeaway').checked;
                const priorityEl = document.getElementById('inputHhPriority');
                const priority = priorityEl ? (parseInt(priorityEl.value, 10) || 1) : 1;
                const checkedDays = Array.from(document.querySelectorAll('input[name="hhDays"]:checked')).map(cb => parseInt(cb.value, 10));

                const payload = {
                    name: name,
                    daysOfWeek: checkedDays,
                    startTime: startTime,
                    endTime: endTime,
                    isActive: true,
                    appliesToTakeaway: takeaway,
                    priority: priority,
                    priceRules: []
                };

                const res = await fetch('/api/happy-hour/schedules', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });

                if (res.ok) {
                    const newSched = await res.json();
                    showToast(t('admin.hh_schedule_created_toast'), 'success');
                    formHh.reset();
                    if (containerForm) containerForm.style.display = 'none';
                    hhAdminState.selectedScheduleId = newSched.id;
                    await loadAdminHappyHour();
                    await checkHappyHourStatus();
                } else {
                    showToast(t('admin.hh_schedule_create_error'), 'error');
                }
            });
        }

        // Add Category Form
        elements.formAddCategory.addEventListener('submit', async (e) => {
            e.preventDefault();
            const name = document.getElementById('inputCatName').value;
            const color = document.getElementById('inputCatColor').value;

            const res = await fetch('/api/catalog/categories', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ name, colorHex: color, displayOrder: state.categories.length + 1, iconName: 'utensils' })
            });

            if (res.ok) {
                showToast(t('admin.category_created_toast', { name }), 'success');
                document.getElementById('inputCatName').value = '';
                await loadCatalogData();
            }
        });

        // Add Product Form
        elements.formAddProduct.addEventListener('submit', async (e) => {
            e.preventDefault();
            const name = document.getElementById('inputProdName').value;
            const categoryId = elements.selectProductCat.value;
            const price = parseFloat(document.getElementById('inputProdPrice').value);
            const costRaw = document.getElementById('inputProdCost').value;
            const taxEl = document.getElementById('selectProdVat');
            const tax = taxEl ? parseFloat(taxEl.value) : 10.0;
            const stationEl = document.getElementById('selectProdStation');
            const station = stationEl ? (stationEl.value || null) : null;
            const quickEl = document.getElementById('checkQuickKey');
            const isQuick = quickEl ? quickEl.checked : false;

            const res = await fetch('/api/catalog/products', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    name,
                    categoryId,
                    price,
                    cost: costRaw === '' ? null : parseFloat(costRaw),
                    taxRatePercent: tax,
                    stationId: station,
                    isQuickKey: isQuick,
                    displayOrder: state.products.length + 1,
                    description: '',
                    colorHex: 'var(--primary)'
                })
            });

            if (res.ok) {
                showToast(t('admin.product_created_toast', { name }), 'success');
                document.getElementById('inputProdName').value = '';
                document.getElementById('inputProdPrice').value = '';
                document.getElementById('inputProdCost').value = '';
                await loadCatalogData();
                await loadAdminCatalog();
            }
        });

        // Add Staff Form
        elements.formAddStaff.addEventListener('submit', async (e) => {
            e.preventDefault();
            const name = document.getElementById('inputStaffName').value;
            const roleEl = document.getElementById('selectStaffRole');
            const role = roleEl ? roleEl.value : 'Waiter';
            const pin = document.getElementById('inputStaffPin').value;

            const res = await fetch('/api/staff', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ name, role, pin })
            });

            if (res.ok) {
                showToast(t('admin.staff_created_toast', { name }), 'success');
                document.getElementById('inputStaffName').value = '';
                document.getElementById('inputStaffPin').value = '';
                await loadAdminStaff();
            } else {
                showToast(await readApiError(res, t('admin.staff_create_error')), 'error');
            }
        });

        // Add Printer Form
        elements.formAddPrinter.addEventListener('submit', async (e) => {
            e.preventDefault();
            const name = document.getElementById('inputPrinterName').value;
            const ip = document.getElementById('inputPrinterIp').value;
            const drawerEl = document.getElementById('checkPrinterDrawer');
            const drawer = drawerEl ? drawerEl.checked : false;

            const res = await fetch('/api/printers', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    name,
                    ipAddress: ip,
                    port: 9100,
                    paperWidthMm: 80,
                    openCashDrawerOnReceipt: drawer,
                    textMode: document.getElementById('newPrinterTextMode')?.checked === true,
                    assignedStationIds: ["HOT_KITCHEN", "RECEIPT"]
                })
            });

            if (res.ok) {
                showToast(t('admin.printer_created_toast', { name }), 'success');
                document.getElementById('inputPrinterName').value = '';
                document.getElementById('inputPrinterIp').value = '';
                document.getElementById('newPrinterTextMode').checked = false;
                await loadAdminPrinters();
            }
        });

        // Fiscal Reports (NF525)
        if (elements.btnPreviewX) {
            elements.btnPreviewX.addEventListener('click', async () => {
                await previewXReport();
                showToast(t('fiscal.x_report_refreshed_toast'), 'info');
            });
        }

        if (elements.btnExecuteZ) {
            elements.btnExecuteZ.addEventListener('click', async () => {
                const managerId = state.operator?.id || '01a067d9-b8b9-7b6a-8b3c-d272e6128c35';
                const managerName = state.operator?.name || 'Alexandre Dupont (Manager)';
                try {
                    await ensureAuthToken();
                    const headers = { 'Content-Type': 'application/json' };
                    if (state.token) {
                        headers['Authorization'] = `Bearer ${state.token}`;
                    }
                    const res = await fetch('/api/fiscal/z-closure', {
                        method: 'POST',
                        headers: headers,
                        body: JSON.stringify({
                            terminalId: fiscalTerminal(),
                            managerId: managerId,
                            managerName: managerName
                        })
                    });
                    if (res.ok) {
                        const closure = await res.json();
                        renderFiscalSlip(closure, true);
                        showToast(t('fiscal.z_closure_success_toast'), 'success');
                        if (closure.printQueued === false) showToast(t('payment.print_not_queued'), 'warning');
                    } else {
                        const err = await res.json().catch(() => ({ message: t('fiscal.z_closure_error') }));
                        showToast(err.message || t('fiscal.z_closure_error'), 'error');
                    }
                } catch (err) {
                    console.error('Erreur clôture Z:', err);
                    showToast(t('fiscal.z_closure_network_error'), 'error');
                }
            });
        }

        if (elements.btnPrintXReport) elements.btnPrintXReport.addEventListener('click', () => postFiscalPrint('/api/fiscal/x-report/print'));
        if (elements.btnReprintZ) elements.btnReprintZ.addEventListener('click', () => postFiscalPrint('/api/fiscal/latest-closure/print'));

        if (elements.btnReprintReceipt) {
            elements.btnReprintReceipt.addEventListener('click', async () => {
                const val = elements.reprintReceiptInput?.value?.trim();
                if (val) await reprintReceipt(val);
            });
        }

        if (elements.btnReprintCurrentReceipt) {
            elements.btnReprintCurrentReceipt.addEventListener('click', async () => {
                if (!state.lastPaidReceiptNumber) return;
                const data = await reprintReceipt(state.lastPaidReceiptNumber);
                if (data && elements.reprintCurrentReceiptNotice) {
                    elements.reprintCurrentReceiptNotice.textContent = t('fiscal.duplicate_banner', { number: data.duplicateNumber });
                    elements.reprintCurrentReceiptNotice.style.display = 'block';
                }
            });
        }

        if (elements.periodClosureType) {
            elements.periodClosureType.addEventListener('change', updateDefaultPeriodKey);
            updateDefaultPeriodKey();
        }
        if (elements.btnExecutePeriodClosure) {
            elements.btnExecutePeriodClosure.addEventListener('click', executePeriodClosure);
        }
        if (elements.btnVerifyArchive) {
            elements.btnVerifyArchive.addEventListener('click', verifyArchiveFile);
        }
        if (elements.periodClosuresTableBody) {
            elements.periodClosuresTableBody.addEventListener('click', async (e) => {
                const btn = e.target.closest('.btn-create-archive');
                if (!btn) return;
                const closureId = btn.dataset.closureId;
                if (!closureId) return;
                btn.disabled = true;
                await createArchive(closureId);
            });
        }

        if (elements.btnVerifyChains) {
            elements.btnVerifyChains.addEventListener('click', async () => {
                try {
                    await ensureAuthToken();
                    const headers = { 'Content-Type': 'application/json' };
                    if (state.token) {
                        headers['Authorization'] = `Bearer ${state.token}`;
                    }
                    elements.btnVerifyChains.disabled = true;

                    const res = await fetch('/api/fiscal/verify', {
                        method: 'POST',
                        headers: headers
                    });

                    if (res.ok) {
                        const data = await res.json();
                        renderVerificationResult(data);
                        if (data.isValid) {
                            showToast(t('fiscal.verification_success'), 'success');
                        } else {
                            showToast(t('fiscal.verification_failed'), 'error');
                        }
                    } else {
                        const err = await res.json().catch(() => ({ message: t('fiscal.verify_error') }));
                        showToast(err.message || t('fiscal.verify_error'), 'error');
                    }
                } catch (err) {
                    console.error('Erreur vérification chaînes:', err);
                    showToast(t('fiscal.verify_error'), 'error');
                } finally {
                    elements.btnVerifyChains.disabled = false;
                }
            });
        }

        // FEC Export Handler
        if (elements.btnExportFec) {
            const now = new Date();
            const firstDay = new Date(now.getFullYear(), now.getMonth(), 1);
            if (elements.fecStartDate && !elements.fecStartDate.value) {
                // en-CA = AAAA-MM-JJ en heure locale ; toISOString donnerait la veille du 1er à Paris.
                elements.fecStartDate.value = firstDay.toLocaleDateString('en-CA');
            }
            if (elements.fecEndDate && !elements.fecEndDate.value) {
                elements.fecEndDate.value = now.toLocaleDateString('en-CA');
            }

            elements.btnExportFec.addEventListener('click', async () => {
                const startDate = elements.fecStartDate ? elements.fecStartDate.value : '';
                const endDate = elements.fecEndDate ? elements.fecEndDate.value : '';
                const siren = elements.fecSiren ? elements.fecSiren.value.trim() : '123456789';

                if (elements.fecStatusMessage) {
                    elements.fecStatusMessage.textContent = t('fiscal.fec_generating_status');
                    elements.fecStatusMessage.style.color = 'var(--primary)';
                }

                try {
                    let url = `/api/fiscal/fec?siren=${encodeURIComponent(siren)}`;
                    if (startDate) url += `&from=${encodeURIComponent(startDate + 'T00:00:00Z')}`;
                    if (endDate) url += `&to=${encodeURIComponent(endDate + 'T23:59:59Z')}`;

                    const res = await fetch(url);
                    if (res.ok) {
                        const filename = await downloadAttachment(res, `${siren}FEC${endDate ? endDate.replace(/-/g, '') : '20261231'}.txt`);

                        if (elements.fecStatusMessage) {
                            elements.fecStatusMessage.textContent = t('fiscal.fec_generated_status', { filename });
                            elements.fecStatusMessage.style.color = 'var(--success)';
                        }
                        showToast(t('fiscal.fec_downloaded_toast', { filename }), 'success');
                    } else if (res.status === 401 || res.status === 403) {
                        if (elements.fecStatusMessage) {
                            elements.fecStatusMessage.textContent = t('fiscal.fec_insufficient_privileges_status');
                            elements.fecStatusMessage.style.color = 'var(--danger)';
                        }
                        showToast(t('fiscal.fec_export_denied_toast'), 'error');
                    } else {
                        if (elements.fecStatusMessage) {
                            elements.fecStatusMessage.textContent = t('fiscal.fec_generation_error_status', { status: res.status });
                            elements.fecStatusMessage.style.color = 'var(--danger)';
                        }
                        showToast(t('fiscal.fec_generation_error_toast'), 'error');
                    }
                } catch (err) {
                    console.error('Erreur export FEC:', err);
                    if (elements.fecStatusMessage) {
                        elements.fecStatusMessage.textContent = t('fiscal.fec_communication_error_status');
                        elements.fecStatusMessage.style.color = 'var(--danger)';
                    }
                    showToast(t('fiscal.fec_download_error_toast'), 'error');
                }
            });
        }

        elements.btnExportSalesCsv?.addEventListener('click', async () => {
            const from = elements.fecStartDate.value;
            const to = elements.fecEndDate.value;
            const status = (key, params, color) => {
                elements.fecStatusMessage.textContent = t(key, params);
                elements.fecStatusMessage.style.color = color;
            };
            if (!from || !to) {
                status('fiscal.sales_csv_dates_required', undefined, 'var(--danger)');
                return;
            }
            try {
                const res = await fetch(`/api/fiscal/sales-csv?from=${encodeURIComponent(from)}&to=${encodeURIComponent(to)}`);
                if (res.ok) {
                    const filename = await downloadAttachment(res, 'ventes.csv');
                    status('fiscal.sales_csv_done', { filename }, 'var(--success)');
                } else if (res.status === 401 || res.status === 403) {
                    status('fiscal.fec_insufficient_privileges_status', undefined, 'var(--danger)');
                } else {
                    status('fiscal.fec_generation_error_status', { status: res.status }, 'var(--danger)');
                }
            } catch (err) {
                console.error('Erreur export CSV des ventes:', err);
                status('fiscal.fec_communication_error_status', undefined, 'var(--danger)');
            }
        });

        // Network Sync Handlers
        setupNetworkSyncHandlers();
        setupDevicePairingHandlers();
        setupDeviceAdminHandlers();
    }

    // ==================== FISCAL TRAIL & NF525 REPORTS ====================
    async function loadFiscalViewData() {
        try {
            await ensureAuthToken();
            loadPrintSettings();
            await loadPeriodClosures();
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
            const res = await fetch(`/api/fiscal/latest-closure?terminalId=${encodeURIComponent(fiscalTerminal())}`, { headers });
            if (res.ok) {
                const closure = await res.json();
                renderFiscalSlip(closure, true);
            } else {
                await previewXReport();
            }
        } catch {
            await previewXReport();
        }
    }

    async function postFiscalPrint(path) {
        await ensureAuthToken();
        const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
        const res = await fetch(`${path}?terminalId=${encodeURIComponent(fiscalTerminal())}`, { method: 'POST', headers });
        if (!res.ok) {
            showToast(await readApiError(res, t('fiscal.print_error')), 'error');
            return;
        }
        const data = await res.json();
        if (data.duplicateNumber) {
            if (elements.slipDuplicateBanner) {
                elements.slipDuplicateBanner.textContent = t('fiscal.duplicate_banner', { number: data.duplicateNumber });
                elements.slipDuplicateBanner.style.display = 'block';
            }
            showToast(t('fiscal.duplicate_queued', { number: data.duplicateNumber }), 'success');
        } else {
            if (elements.slipDuplicateBanner) {
                elements.slipDuplicateBanner.style.display = 'none';
            }
            showToast(data.printQueued ? t('fiscal.print_queued') : t('payment.print_not_queued'), data.printQueued ? 'success' : 'warning');
        }
    }

    async function reprintReceipt(receiptIdentifier) {
        if (!receiptIdentifier) return null;
        await ensureAuthToken();
        const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
        try {
            const res = await fetch(`/api/checkout/receipts/${encodeURIComponent(receiptIdentifier)}/reprint`, { method: 'POST', headers });
            if (!res.ok) {
                const err = await readApiError(res, t('fiscal.print_error'));
                showToast(err, 'error');
                if (elements.reprintReceiptResult) {
                    elements.reprintReceiptResult.style.display = 'block';
                    elements.reprintReceiptResult.style.background = 'rgba(212,70,42,0.15)';
                    elements.reprintReceiptResult.style.border = '1px solid var(--danger)';
                    elements.reprintReceiptResult.style.color = 'var(--danger)';
                    elements.reprintReceiptResult.textContent = err;
                }
                return null;
            }
            const data = await res.json();
            const msg = t('fiscal.receipt_reprinted_success', { number: data.duplicateNumber });
            showToast(msg, 'success');
            if (elements.reprintReceiptResult) {
                elements.reprintReceiptResult.style.display = 'block';
                elements.reprintReceiptResult.style.background = 'rgba(47,125,79,0.15)';
                elements.reprintReceiptResult.style.border = '1px solid var(--success)';
                elements.reprintReceiptResult.style.color = 'var(--success)';
                elements.reprintReceiptResult.textContent = msg;
            }
            return data;
        } catch (err) {
            console.error('Erreur réimpression reçu:', err);
            showToast(t('fiscal.print_error'), 'error');
            return null;
        }
    }

    async function previewXReport() {
        if (elements.slipDuplicateBanner) {
            elements.slipDuplicateBanner.style.display = 'none';
        }
        try {
            await ensureAuthToken();
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
            const res = await fetch(`/api/fiscal/x-report?terminalId=${encodeURIComponent(fiscalTerminal())}`, { headers });
            if (res.ok) {
                const data = await res.json();
                renderFiscalSlip(data, false);
            }
        } catch (err) {
            console.error('Erreur chargement Rapport X:', err);
        }
    }

    function renderFiscalSlip(data, isZClosure = true) {
        if (!data) return;

        if (elements.slipTitle) {
            elements.slipTitle.textContent = isZClosure
                ? t('fiscal.slip_title_z', { sequence: data.closureSequence || 1 })
                : t('fiscal.slip_title_x');
        }

        if (elements.slipDate) {
            const d = data.closedAtUtc || data.periodEndUtc || new Date().toISOString();
            elements.slipDate.textContent = t('fiscal.slip_date_value', { date: d.replace('T', ' ').substring(0, 19) });
        }

        if (elements.slipTerminal) {
            elements.slipTerminal.textContent = t('fiscal.slip_terminal_value', { id: data.terminalId || fiscalTerminal() });
        }

        if (elements.slipTotalTtc) {
            elements.slipTotalTtc.textContent = `${(data.totalSalesTtc || 0).toFixed(2)} €`;
        }

        if (elements.slipTotalHt) {
            elements.slipTotalHt.textContent = `${(data.totalSalesHt || 0).toFixed(2)} €`;
        }

        if (elements.slipCount) {
            elements.slipCount.textContent = data.receiptCount !== undefined ? data.receiptCount : '0';
        }

        if (elements.slipPerpetual) {
            elements.slipPerpetual.textContent = `${(data.perpetualGrandTotal || 0).toFixed(2)} €`;
        }

        // Cumul de l'exercice : seulement sur un Z signé en version 3 (absent d'un rapport X).
        if (elements.rowFiscalYear) {
            const yearTotal = isZClosure ? data.fiscalYearTotal : null;
            elements.rowFiscalYear.hidden = yearTotal == null;
            if (elements.slipFiscalYear) elements.slipFiscalYear.textContent = yearTotal == null ? '' : `${Number(yearTotal).toFixed(2)} €`;
        }

        if (elements.slipHash) {
            elements.slipHash.textContent = data.signatureHash || t('fiscal.slip_hash_pending_z');
        }

        if (elements.slipTag) {
            elements.slipTag.textContent = isZClosure
                ? t('fiscal.slip_chain_sealed')
                : t('fiscal.slip_live_data_unsealed');
            elements.slipTag.style.color = isZClosure ? 'var(--success)' : 'var(--primary)';
        }

        // Articles vendus par famille (informatif, hors signature), comme le ticket imprimé.
        if (elements.slipItems) {
            const categories = data.details?.categories || [];
            const row = (label, cents, strong = false) => `
                <div class="slip-row" style="font-size:0.85rem;${strong ? ' font-weight:700;' : ''}">
                    <span>${label}</span><span>${(cents / 100).toFixed(2)} €</span>
                </div>`;
            elements.slipItems.innerHTML = categories.length === 0 ? '' : `
                <div style="border-top:1px dashed #444; margin-top:6px; padding-top:6px; text-align:center; font-weight:700;">${t('fiscal.slip_items_title')}</div>
                ${data.details.hasGlobalDiscount ? `<div style="font-size:0.8rem; color:var(--text-muted);">${t('fiscal.slip_items_before_discount')}</div>` : ''}
                ${categories.map(group => `
                    <div style="font-weight:700; margin-top:4px;">${escapeHtml(group.categoryName ?? t('fiscal.slip_other_category'))}</div>
                    ${group.items.map(item => row(`${Number(item.quantity)}x ${escapeHtml(item.productName)}`, item.totalTtcCents)).join('')}
                    ${row(t('fiscal.slip_subtotal'), group.subtotalTtcCents, true)}
                `).join('')}`;
            // Ventes au paiement fictif : comprises dans les totaux signés, signalées à part (BOFiP § 150).
            const sim = data.details?.activity;
            if (sim?.simulationCount > 0) elements.slipItems.innerHTML += row(t('fiscal.slip_simulation', { count: Number(sim.simulationCount) }), sim.simulationCents, true);
        }

        // Dynamic VAT rows
        if (elements.slipVatBreakdown) {
            if (data.vatBreakdown && Object.keys(data.vatBreakdown).length > 0) {
                elements.slipVatBreakdown.innerHTML = Object.entries(data.vatBreakdown).map(([rate, amount]) => `
                    <div class="slip-row" style="font-size:0.85rem; color:var(--text-muted);">
                        <span>${t('fiscal.slip_vat_row_label', { rate: escapeHtml(rate) })}</span>
                        <span>${Number(amount).toFixed(2)} €</span>
                    </div>
                `).join('');
            } else {
                elements.slipVatBreakdown.innerHTML = '';
            }
        }

        // Dynamic Payment tenders rows
        if (elements.slipPaymentBreakdown) {
            if (data.paymentTotals && Object.keys(data.paymentTotals).length > 0) {
                elements.slipPaymentBreakdown.innerHTML = Object.entries(data.paymentTotals).map(([method, amount]) => `
                    <div class="slip-row" style="font-size:0.85rem; color:var(--text-muted);">
                        <span>${t('fiscal.slip_payment_row_label', { method: escapeHtml(method) })}</span>
                        <span>${Number(amount).toFixed(2)} €</span>
                    </div>
                `).join('');
            } else {
                elements.slipPaymentBreakdown.innerHTML = '';
            }
        }
    }

    function renderVerificationResult(data) {
        if (!elements.fiscalVerificationPanel) return;
        elements.fiscalVerificationPanel.style.display = 'block';

        if (elements.fiscalVerificationSummary) {
            if (data.isValid) {
                elements.fiscalVerificationSummary.style.background = 'rgba(47,125,79, 0.15)';
                elements.fiscalVerificationSummary.style.color = 'var(--success)';
                elements.fiscalVerificationSummary.style.border = '1px solid rgba(47,125,79, 0.3)';
                elements.fiscalVerificationSummary.innerHTML = '✓ ' + t('fiscal.verification_success') + ' (' + new Date(data.checkedAtUtc).toLocaleString() + ')';
            } else {
                elements.fiscalVerificationSummary.style.background = 'rgba(212,70,42, 0.15)';
                elements.fiscalVerificationSummary.style.color = 'var(--danger)';
                elements.fiscalVerificationSummary.style.border = '1px solid rgba(212,70,42, 0.3)';
                elements.fiscalVerificationSummary.innerHTML = '⚠️ ' + t('fiscal.verification_failed') + ' (' + new Date(data.checkedAtUtc).toLocaleString() + ')';
            }
        }

        if (elements.fiscalChainsTableBody) {
            elements.fiscalChainsTableBody.innerHTML = '';
            (data.chains || []).forEach(chain => {
                const tr = document.createElement('tr');
                tr.style.borderBottom = '1px solid rgb(var(--veil) / 0.05)';

                const tdChain = document.createElement('td');
                tdChain.style.padding = '8px';
                tdChain.textContent = chain.chain;
                tr.appendChild(tdChain);

                const tdTerminal = document.createElement('td');
                tdTerminal.style.padding = '8px';
                tdTerminal.textContent = chain.terminalId || t('fiscal.global');
                tr.appendChild(tdTerminal);

                const tdCount = document.createElement('td');
                tdCount.style.padding = '8px';
                tdCount.textContent = chain.checkedCount + (chain.legacyCount != null ? ' (+' + chain.legacyCount + ' ' + (t('fiscal.legacy') || 'legacy') + ')' : '');
                tr.appendChild(tdCount);

                const tdStatus = document.createElement('td');
                tdStatus.style.padding = '8px';
                tdStatus.innerHTML = chain.isValid
                    ? '<span style="color:var(--success); font-weight:600;">' + t('fiscal.status_valid') + '</span>'
                    : '<span style="color:var(--danger); font-weight:600;">' + t('fiscal.status_broken') + '</span>';
                tr.appendChild(tdStatus);

                const tdDetails = document.createElement('td');
                tdDetails.style.padding = '8px';
                if (chain.break) {
                    tdDetails.innerHTML = `<span style="color:var(--danger);">${escapeHtml(chain.break.kind)} (seq #${escapeHtml(chain.break.sequenceNumber)}${chain.break.reference ? ' - ' + escapeHtml(chain.break.reference) : ''})</span>`;
                } else {
                    tdDetails.textContent = '—';
                }
                tr.appendChild(tdDetails);

                elements.fiscalChainsTableBody.appendChild(tr);
            });
        }
    }

    function updateDefaultPeriodKey() {
        if (!elements.periodClosureKey || !elements.periodClosureType) return;
        const now = new Date();
        if (elements.periodClosureType.value === 'annual') {
            elements.periodClosureKey.value = String(now.getFullYear() - 1);
            elements.periodClosureKey.placeholder = '2025';
        } else {
            const prevMonthDate = new Date(now.getFullYear(), now.getMonth() - 1, 1);
            const y = prevMonthDate.getFullYear();
            const m = String(prevMonthDate.getMonth() + 1).padStart(2, '0');
            elements.periodClosureKey.value = `${y}-${m}`;
            elements.periodClosureKey.placeholder = `${y}-${m}`;
        }
    }

    async function loadPeriodClosures() {
        if (!elements.periodClosuresTableBody) return;
        try {
            await ensureAuthToken();
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
            await loadArchives();
            const res = await fetch(`/api/fiscal/period-closures?terminalId=${encodeURIComponent(fiscalTerminal())}`, { headers });
            if (!res.ok) return;
            const closures = await res.json();
            renderPeriodClosures(closures);
        } catch (err) {
            console.error('Erreur chargement des clôtures de période:', err);
        }
    }

    async function loadArchives() {
        if (!elements.archivesTableBody) return;
        try {
            await ensureAuthToken();
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};
            const res = await fetch('/api/fiscal/archives', { headers });
            if (!res.ok) return;
            const archives = await res.json();
            state.archives = archives || [];
            renderArchives(state.archives);
        } catch (err) {
            console.error('Erreur chargement des archives:', err);
        }
    }

    function renderArchives(archives) {
        if (!elements.archivesTableBody) return;
        elements.archivesTableBody.innerHTML = '';
        if (!archives || archives.length === 0) {
            const tr = document.createElement('tr');
            tr.innerHTML = `<td colspan="7" style="padding:16px; text-align:center; color:var(--text-muted);">—</td>`;
            elements.archivesTableBody.appendChild(tr);
            return;
        }

        archives.forEach(a => {
            const tr = document.createElement('tr');
            tr.style.borderBottom = '1px solid rgb(var(--veil) / 0.05)';
            const dateStr = a.createdAtUtc ? new Date(a.createdAtUtc).toLocaleString() : '—';
            const sigTrunc = a.signatureHash ? a.signatureHash.substring(0, 16) + '...' : '—';
            const sizeKb = (a.fileSizeBytes / 1024).toFixed(1) + ' KB';

            tr.innerHTML = `
                <td style="padding:8px; font-family:monospace;">#${a.archiveSequence}</td>
                <td style="padding:8px; font-weight:600; font-family:monospace; font-size:0.85rem;">${escapeHtml(a.fileName)}</td>
                <td style="padding:8px;"><span style="display:inline-block; padding:2px 8px; border-radius:4px; font-size:0.78rem; font-weight:600; background:rgb(var(--veil) / 0.15); color:var(--primary);">${escapeHtml(a.periodKey)}</span></td>
                <td style="padding:8px; font-size:0.85rem; color:var(--text-muted);">${sizeKb}</td>
                <td style="padding:8px; font-size:0.82rem; color:var(--text-muted);">${dateStr}</td>
                <td style="padding:8px; font-family:monospace; font-size:0.75rem; color:var(--text-muted);" title="${escapeHtml(a.signatureHash || '')}">${escapeHtml(sigTrunc)}</td>
                <td style="padding:8px;">
                    <a href="/api/fiscal/archives/${escapeHtml(a.id)}/file" download="${escapeHtml(a.fileName)}" class="btn-fiscal" style="padding:4px 10px; font-size:0.78rem; background:var(--primary); color:#fff; text-decoration:none; display:inline-block; border-radius:4px;">${t('fiscal.action_download')}</a>
                </td>
            `;
            elements.archivesTableBody.appendChild(tr);
        });
    }

    function renderPeriodClosures(closures) {
        if (!elements.periodClosuresTableBody) return;
        elements.periodClosuresTableBody.innerHTML = '';
        if (!closures || closures.length === 0) {
            const tr = document.createElement('tr');
            tr.innerHTML = `<td colspan="8" style="padding:16px; text-align:center; color:var(--text-muted);">—</td>`;
            elements.periodClosuresTableBody.appendChild(tr);
            return;
        }

        closures.forEach(c => {
            const tr = document.createElement('tr');
            tr.style.borderBottom = '1px solid rgb(var(--veil) / 0.05)';
            const typeLabel = c.periodType === 'monthly' ? t('fiscal.period_monthly') : t('fiscal.period_annual');
            const totalTtcFormatted = (c.totalTtcCents != null ? (c.totalTtcCents / 100).toFixed(2) : (c.totalTtc || 0).toFixed(2)) + ' €';
            const grandTotalFormatted = (c.perpetualGrandTotalCents != null ? (c.perpetualGrandTotalCents / 100).toFixed(2) : (c.perpetualGrandTotal || 0).toFixed(2)) + ' €';
            const dateStr = c.createdAtUtc ? new Date(c.createdAtUtc).toLocaleString() : '—';
            const sigTrunc = c.signatureHash ? c.signatureHash.substring(0, 16) + '...' : '—';

            const existingArchive = (state.archives || []).find(a => a.periodClosureId === c.id);
            let actionHtml = '';
            if (existingArchive) {
                actionHtml = `<a href="/api/fiscal/archives/${escapeHtml(existingArchive.id)}/file" download="${escapeHtml(existingArchive.fileName)}" class="btn-fiscal" style="padding:4px 8px; font-size:0.75rem; background:var(--primary); color:#fff; text-decoration:none; display:inline-block; border-radius:4px;">${t('fiscal.action_download')}</a>`;
            } else {
                actionHtml = `<button class="btn-create-archive" data-closure-id="${escapeHtml(c.id)}" style="padding:4px 8px; font-size:0.75rem; background:#5f6670; color:#fff; border:none; border-radius:4px; cursor:pointer;">${t('fiscal.action_archive')}</button>`;
            }

            tr.innerHTML = `
                <td style="padding:8px;"><span style="display:inline-block; padding:2px 8px; border-radius:4px; font-size:0.78rem; font-weight:600; background:rgb(var(--veil) / 0.15); color:var(--primary);">${escapeHtml(typeLabel)}</span></td>
                <td style="padding:8px; font-weight:600;">${escapeHtml(c.periodKey)}</td>
                <td style="padding:8px; font-family:monospace;">#${c.closureSequence}</td>
                <td style="padding:8px; font-weight:600;">${totalTtcFormatted}</td>
                <td style="padding:8px; font-family:monospace; color:var(--success);">${grandTotalFormatted}</td>
                <td style="padding:8px; font-size:0.82rem; color:var(--text-muted);">${dateStr}</td>
                <td style="padding:8px; font-family:monospace; font-size:0.75rem; color:var(--text-muted);" title="${escapeHtml(c.signatureHash || '')}">${escapeHtml(sigTrunc)}</td>
                <td style="padding:8px;">${actionHtml}</td>
            `;
            elements.periodClosuresTableBody.appendChild(tr);
        });
    }

    async function createArchive(closureId) {
        try {
            await ensureAuthToken();
            const headers = {
                'Content-Type': 'application/json',
                ...(state.token ? { 'Authorization': `Bearer ${state.token}` } : {})
            };
            const res = await fetch('/api/fiscal/archives', {
                method: 'POST',
                headers,
                body: JSON.stringify({ periodClosureId: closureId })
            });
            if (res.ok) {
                showToast(t('fiscal.archive_created_success'), 'success');
                await loadPeriodClosures();
            } else if (res.status === 409) {
                showToast(t('fiscal.archive_exists'), 'warning');
            } else {
                showToast(t('common.error_occurred'), 'error');
            }
        } catch (err) {
            console.error('Erreur création archive:', err);
            showToast(t('common.error_occurred'), 'error');
        }
    }

    async function verifyArchiveFile() {
        if (!elements.btnVerifyArchive || !elements.archiveVerifyFileInput) return;
        const file = elements.archiveVerifyFileInput.files[0];
        if (!file) return;

        if (elements.archiveVerifyAlert) {
            elements.archiveVerifyAlert.style.display = 'none';
            elements.archiveVerifyAlert.textContent = '';
        }
        elements.btnVerifyArchive.disabled = true;

        try {
            await ensureAuthToken();
            const formData = new FormData();
            formData.append('file', file);
            const headers = state.token ? { 'Authorization': `Bearer ${state.token}` } : {};

            const res = await fetch('/api/fiscal/archives/verify', {
                method: 'POST',
                headers,
                body: formData
            });

            if (res.ok) {
                const result = await res.json();
                if (elements.archiveVerifyAlert) {
                    elements.archiveVerifyAlert.style.display = 'block';
                    if (result.isValid) {
                        elements.archiveVerifyAlert.style.background = 'rgba(47,125,79,0.15)';
                        elements.archiveVerifyAlert.style.color = 'var(--success)';
                        elements.archiveVerifyAlert.style.border = '1px solid rgba(47,125,79,0.3)';
                        elements.archiveVerifyAlert.textContent = t('fiscal.archive_valid');
                    } else {
                        elements.archiveVerifyAlert.style.background = 'rgba(212,70,42,0.15)';
                        elements.archiveVerifyAlert.style.color = 'var(--danger)';
                        elements.archiveVerifyAlert.style.border = '1px solid rgba(212,70,42,0.3)';
                        if (result.reason === 'hash_mismatch') {
                            elements.archiveVerifyAlert.textContent = t('fiscal.archive_hash_mismatch');
                        } else if (result.reason === 'unknown_archive') {
                            elements.archiveVerifyAlert.textContent = t('fiscal.archive_unknown');
                        } else if (result.reason === 'chain_break') {
                            elements.archiveVerifyAlert.textContent = t('fiscal.archive_chain_break');
                        } else {
                            elements.archiveVerifyAlert.textContent = result.reason || t('common.error_occurred');
                        }
                    }
                }
            } else {
                if (elements.archiveVerifyAlert) {
                    elements.archiveVerifyAlert.style.display = 'block';
                    elements.archiveVerifyAlert.style.background = 'rgba(212,70,42,0.15)';
                    elements.archiveVerifyAlert.style.color = 'var(--danger)';
                    elements.archiveVerifyAlert.style.border = '1px solid rgba(212,70,42,0.3)';
                    elements.archiveVerifyAlert.textContent = t('common.error_occurred');
                }
            }
        } catch (err) {
            console.error('Erreur vérification archive:', err);
        } finally {
            elements.btnVerifyArchive.disabled = false;
        }
    }

    async function executePeriodClosure() {
        if (!elements.btnExecutePeriodClosure || !elements.periodClosureKey || !elements.periodClosureType) return;
        const periodType = elements.periodClosureType.value;
        const periodKey = elements.periodClosureKey.value.trim();
        if (!periodKey) return;

        if (elements.periodClosureAlert) {
            elements.periodClosureAlert.style.display = 'none';
            elements.periodClosureAlert.textContent = '';
        }
        elements.btnExecutePeriodClosure.disabled = true;

        try {
            await ensureAuthToken();
            const headers = {
                'Content-Type': 'application/json',
                ...(state.token ? { 'Authorization': `Bearer ${state.token}` } : {})
            };
            const res = await fetch('/api/fiscal/period-closures', {
                method: 'POST',
                headers,
                body: JSON.stringify({
                    terminalId: fiscalTerminal(),
                    periodType,
                    periodKey
                })
            });

            if (res.ok) {
                if (elements.periodClosureAlert) {
                    elements.periodClosureAlert.style.display = 'block';
                    elements.periodClosureAlert.style.background = 'rgba(47,125,79,0.15)';
                    elements.periodClosureAlert.style.color = 'var(--success)';
                    elements.periodClosureAlert.style.border = '1px solid rgba(47,125,79,0.3)';
                    elements.periodClosureAlert.textContent = t('fiscal.period_closure_success');
                }
                showToast(t('fiscal.period_closure_success'), 'success');
                await loadPeriodClosures();
            } else if (res.status === 409) {
                const err = await res.json().catch(() => ({}));
                let msg = '';
                if (err.code === 'period_not_ended') {
                    msg = t('fiscal.period_not_ended');
                } else if (err.code === 'period_already_closed') {
                    msg = t('fiscal.period_already_closed');
                } else if (err.code === 'missing_daily_closures') {
                    const daysList = Array.isArray(err.days) ? err.days.join(', ') : '';
                    msg = `${t('fiscal.missing_daily_closures')} ${daysList}`.trim();
                } else if (err.code === 'missing_monthly_closures') {
                    const monthsList = Array.isArray(err.months) ? err.months.join(', ') : '';
                    msg = `${t('fiscal.missing_monthly_closures')} ${monthsList}`.trim();
                } else {
                    msg = err.message || t('common.error_occurred');
                }

                if (elements.periodClosureAlert) {
                    elements.periodClosureAlert.style.display = 'block';
                    elements.periodClosureAlert.style.background = 'rgba(212,70,42,0.15)';
                    elements.periodClosureAlert.style.color = 'var(--danger)';
                    elements.periodClosureAlert.style.border = '1px solid rgba(212,70,42,0.3)';
                    elements.periodClosureAlert.textContent = msg;
                }
                showToast(msg, 'error');
            } else {
                const err = await res.json().catch(() => ({}));
                const msg = err.message || t('common.error_occurred');
                if (elements.periodClosureAlert) {
                    elements.periodClosureAlert.style.display = 'block';
                    elements.periodClosureAlert.style.background = 'rgba(212,70,42,0.15)';
                    elements.periodClosureAlert.style.color = 'var(--danger)';
                    elements.periodClosureAlert.style.border = '1px solid rgba(212,70,42,0.3)';
                    elements.periodClosureAlert.textContent = msg;
                }
                showToast(msg, 'error');
            }
        } catch (err) {
            console.error('Erreur exécution clôture période:', err);
            showToast(t('common.error_occurred'), 'error');
        } finally {
            elements.btnExecutePeriodClosure.disabled = false;
        }
    }

    async function loadNetworkSyncData() {
        try {
            const [netRes, syncRes] = await Promise.all([
                fetch('/api/network/info'),
                fetch('/api/sync/status')
            ]);
            if (netRes.ok) {
                const netInfo = await netRes.json();
                const badge = document.getElementById('connectionBadge');
                if (badge) {
                    badge.innerHTML = `<span class="pulse-dot"></span><span class="status-text">${escapeHtml(netInfo.serverName)} (${escapeHtml(netInfo.primaryIp)}:${escapeHtml(netInfo.port)})</span>`;
                }
            }
            if (syncRes.ok) {
                const syncData = await syncRes.json();
                const pendingEl = document.getElementById('syncPendingCount');
                const completedEl = document.getElementById('syncCompletedCount');
                const timeEl = document.getElementById('syncLastTime');
                if (pendingEl) pendingEl.textContent = t('admin.sync_pending_value', { count: syncData.pendingMessages });
                if (completedEl) completedEl.textContent = t('admin.sync_completed_value', { count: syncData.completedMessages });
                if (timeEl) timeEl.textContent = new Date(syncData.lastSyncUtc).toLocaleTimeString(window.i18n.locale);
            }
        } catch (err) {
            console.error('Erreur chargement statut réseau/synchro:', err);
            const badge = document.getElementById('connectionBadge');
            if (badge) {
                badge.className = 'status-badge offline';
                badge.innerHTML = `<span class="pulse-dot" style="background:var(--danger);"></span><span class="status-text">${t('admin.sync_offline_mode')}</span>`;
            }
        }
    }

    // ==================== APPAIRAGE DES POSTES ====================
    function openDevicePairingModal() {
        const modal = document.getElementById('devicePairingModal');
        if (!modal) return;
        document.getElementById('devicePairingCodeInput').value = '';
        document.getElementById('devicePairingError').textContent = '';
        modal.classList.add('active');
        document.getElementById('devicePairingCodeInput').focus();
    }

    function setupDevicePairingHandlers() {
        const modal = document.getElementById('devicePairingModal');
        document.getElementById('btnCancelDevicePairing')?.addEventListener('click', () => modal.classList.remove('active'));
        document.getElementById('btnConfirmDevicePairing')?.addEventListener('click', async () => {
            const code = document.getElementById('devicePairingCodeInput').value.trim().toUpperCase();
            const errorEl = document.getElementById('devicePairingError');
            if (!code) {
                errorEl.textContent = t('admin.device_pairing_enter_code_error');
                return;
            }
            const res = await fetch('/api/devices/pair', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ code })
            });
            const data = await res.json().catch(() => ({}));
            if (!res.ok) {
                errorEl.textContent = data.message || t('admin.device_pairing_invalid_code_error');
                return;
            }
            storeDevice({ token: data.token, terminalId: data.terminalId, name: data.name });
            modal.classList.remove('active');
            showToast(t('admin.device_paired_toast', { name: data.name, terminalId: data.terminalId }), 'success');
        });
    }

    function escapeHtml(value) {
        return String(value).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    }

    async function loadAdminDevices() {
        const list = document.getElementById('adminDevicesList');
        if (!list) return;
        const res = await fetch('/api/devices');
        if (!res.ok) {
            list.innerHTML = `<div style="color:var(--text-muted);">${t('admin.devices_managers_only')}</div>`;
            return;
        }
        const devices = await res.json();
        if (!state.printers || state.printers.length === 0) {
            const pr = await fetch('/api/printers');
            state.printers = pr.ok ? await pr.json() : [];
        }
        list.innerHTML = devices.length === 0
            ? `<div style="color:var(--text-muted);">${t('admin.devices_none_paired')}</div>`
            : devices.map(d => `
                <div class="item-list-row" data-device-id="${escapeHtml(d.id)}">
                    <div>
                        <strong>${escapeHtml(d.name)}</strong>
                        <span style="color:var(--text-muted);">${escapeHtml(d.terminalId)} · ${escapeHtml(deviceRoleLabel(d.role))}</span>
                        <div style="font-size:0.8rem; color:var(--text-muted);">${d.isRevoked ? t('admin.device_revoked') : (d.lastSeenUtc ? t('admin.device_last_seen', { date: new Date(d.lastSeenUtc).toLocaleString(window.i18n.locale) }) : t('admin.device_never_used'))}</div>
                    </div>
                    ${d.isRevoked ? '' : `<select class="device-receipt-printer" data-device-id="${escapeHtml(d.id)}" aria-label="${t('admin.device_receipt_printer_label')}">
                        <option value="">${t('admin.device_receipt_printer_default')}</option>
                        ${(state.printers || []).filter(p => p.isActive !== false).map(p => `<option value="${escapeHtml(p.id)}" ${p.id === d.receiptPrinterId ? 'selected' : ''}>${escapeHtml(p.name)}</option>`).join('')}
                    </select>
                    <button type="button" class="btn-archive btn-revoke-device" data-device-id="${escapeHtml(d.id)}">${t('admin.device_revoke_btn')}</button>`}
                </div>`).join('');
        list.querySelectorAll('.device-receipt-printer').forEach(sel => sel.addEventListener('change', async () => {
            const r = await fetch(`/api/devices/${sel.dataset.deviceId}/receipt-printer`, {
                method: 'PUT', headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ printerId: sel.value || null })
            });
            showToast(r.ok ? t('admin.device_receipt_printer_saved') : await readApiError(r, t('admin.device_receipt_printer_error')), r.ok ? 'success' : 'error');
        }));
        list.querySelectorAll('.btn-revoke-device').forEach(btn => btn.addEventListener('click', async () => {
            if (!confirm(t('admin.device_revoke_confirm'))) return;
            const r = await fetch(`/api/devices/${btn.dataset.deviceId}/revoke`, { method: 'POST' });
            if (r.ok) {
                showToast(t('admin.device_revoked_toast'), 'success');
                await loadAdminDevices();
            } else {
                showToast(t('admin.device_revoke_error'), 'error');
            }
        }));
    }

    async function loadAdminBackup() {
        const body = document.getElementById('backupStatusBody');
        const runBtn = document.getElementById('btnBackupRun');
        if (!body || !runBtn) return;
        const res = await fetch('/api/backup/status');
        if (!res.ok) {
            body.innerHTML = `<div style="color:var(--text-muted);">${t('admin.devices_managers_only')}</div>`;
            runBtn.style.display = 'none';
            return;
        }
        const s = await res.json();
        const when = (iso) => new Date(iso).toLocaleString(window.i18n.locale);
        const row = (label, value) => `<div class="item-list-row"><span>${t(label)}</span><strong>${escapeHtml(value)}</strong></div>`;
        const kb = (n) => `${Math.max(1, Math.round(n / 1024)).toLocaleString(window.i18n.locale)} ko`;
        let html = '';
        if (!s.configured) {
            html += `<div style="color:var(--warning, #c0392b); margin-bottom:10px;">${t('admin.backup_not_configured')}</div>`;
        } else {
            html += row('admin.backup_status_label', t(s.overdue ? 'admin.backup_overdue' : 'admin.backup_up_to_date'));
        }
        html += row('admin.backup_last_success', s.lastSuccessUtc ? when(s.lastSuccessUtc) : t('admin.backup_never'));
        if (s.lastFileName) html += row('admin.backup_last_file', `${s.lastFileName} (${kb(s.lastSizeBytes)})`);
        html += row('admin.backup_copies', String(s.copies));
        html += row('admin.backup_folder', s.folder);
        if (s.lastError) {
            html += `<div style="color:var(--warning, #c0392b); margin-top:8px;">${escapeHtml(t('admin.backup_last_error', { date: when(s.lastFailureUtc), error: s.lastError }))}</div>`;
        }
        body.innerHTML = html;
        runBtn.style.display = '';
        runBtn.disabled = !s.configured;
    }

    document.getElementById('btnBackupRun')?.addEventListener('click', async (e) => {
        const btn = e.currentTarget;
        btn.disabled = true;
        try {
            const r = await fetch('/api/backup/run', { method: 'POST' });
            if (r.ok) {
                const done = await r.json();
                showToast(t('admin.backup_run_done', { file: done.fileName }), 'success');
            } else {
                showToast(t('admin.backup_run_error'), 'error');
            }
        } finally {
            await loadAdminBackup();
        }
    });

    let pairingCountdown = null;

    function setupDeviceAdminHandlers() {
        document.getElementById('settingsReceiptLanguage')?.addEventListener('change', savePrintSettings);
        document.getElementById('settingsKitchenLanguage')?.addEventListener('change', savePrintSettings);
        document.getElementById('formEstablishmentSettings')?.addEventListener('submit', saveEstablishmentSettings);
        document.getElementById('formDevicePairingCode')?.addEventListener('submit', async (e) => {
            e.preventDefault();
            const name = document.getElementById('inputDeviceName').value.trim();
            const role = document.getElementById('selectDeviceRole').value;
            const res = await fetch('/api/devices/pairing-codes', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ name, role })
            });
            const data = await res.json().catch(() => ({}));
            if (!res.ok) {
                showToast(data.message || t('admin.device_pairing_code_gen_error'), 'error');
                return;
            }
            document.getElementById('devicePairingQr').src = `data:image/png;base64,${data.qrPngBase64}`;
            document.getElementById('devicePairingCode').textContent = data.code;
            document.getElementById('devicePairingCodeResult').style.display = 'block';
            const expiry = document.getElementById('devicePairingExpiry');
            clearInterval(pairingCountdown);
            const tick = () => {
                const seconds = Math.max(0, Math.round((new Date(data.expiresAtUtc) - Date.now()) / 1000));
                expiry.textContent = seconds > 0
                    ? t('admin.device_pairing_expires_in', { time: `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}` })
                    : t('admin.device_pairing_code_expired');
                if (seconds === 0) clearInterval(pairingCountdown);
            };
            tick();
            pairingCountdown = setInterval(tick, 1000);
        });
    }

    // Enregistre la pièce jointe d'une réponse sous le nom donné par le serveur ; rend ce nom.
    async function downloadAttachment(res, fallbackName) {
        const match = res.headers.get('content-disposition')?.match(/filename[^;=\n]*=((['"]).*?\2|[^;\n]*)/);
        const filename = match?.[1] ? match[1].replace(/['"]/g, '') : fallbackName;
        const downloadUrl = window.URL.createObjectURL(await res.blob());
        const a = document.createElement('a');
        a.style.display = 'none';
        a.href = downloadUrl;
        a.download = filename;
        document.body.appendChild(a);
        a.click();
        window.URL.revokeObjectURL(downloadUrl);
        a.remove();
        return filename;
    }

    function setupNetworkSyncHandlers() {
        const formManual = document.getElementById('formManualServerConfig');
        const btnTest = document.getElementById('btnTestServerConn');
        const btnForceSync = document.getElementById('btnForceSyncNow');

        if (btnTest) {
            btnTest.addEventListener('click', async () => {
                const url = document.getElementById('inputManualServerUrl').value.trim();
                const start = performance.now();
                try {
                    const res = await fetch(`${url}/api/health`, { method: 'GET' });
                    const duration = Math.round(performance.now() - start);
                    if (res.ok) {
                        showToast(t('admin.server_connection_success_toast', { duration }), 'success');
                    } else {
                        showToast(t('admin.server_connection_http_error_toast', { status: res.status }), 'error');
                    }
                } catch (err) {
                    showToast(t('admin.server_unreachable_toast', { url }), 'error');
                }
            });
        }

        if (formManual) {
            formManual.addEventListener('submit', (e) => {
                e.preventDefault();
                const url = document.getElementById('inputManualServerUrl').value.trim();
                localStorage.setItem('pos_master_server_url', url);
                showToast(t('admin.server_address_saved_toast', { url }), 'success');
                loadNetworkSyncData();
            });
        }

        if (btnForceSync) {
            btnForceSync.addEventListener('click', async () => {
                try {
                    const res = await fetch('/api/sync/batch', {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({ messages: [] })
                    });
                    if (res.ok) {
                        showToast(t('admin.sync_outbox_success_toast'), 'success');
                        await loadNetworkSyncData();
                    }
                } catch (err) {
                    showToast(t('admin.sync_error_toast'), 'error');
                }
            });
        }
    }

    function setSelectValue(id, value) {
        const select = document.getElementById(id);
        if (!select) return;
        if (![...select.options].some(o => o.value === value)) {
            const opt = document.createElement('option');
            opt.value = value;
            opt.textContent = value;
            select.appendChild(opt);
        }
        select.value = value;
    }

    async function readApiError(res, fallback) {
        try {
            const data = await res.json();
            return data.message || data.Message || data.errorMessage || `${fallback} (${res.status})`;
        } catch {
            return `${fallback} (${res.status})`;
        }
    }

    function printerToUpdatePayload(pr) {
        return {
            name: pr.name,
            ipAddress: pr.ipAddress,
            port: pr.port,
            paperWidthMm: pr.paperWidthMm || 80,
            hasCashDrawer: !!pr.openCashDrawerOnReceipt,
            targetStations: pr.assignedStationIds || [],
            isActive: pr.isActive !== false,
            textMode: !!pr.textMode
        };
    }

    function savePrinter(id, payload) {
        return fetch(`/api/printers/${id}`, {
            method: 'PUT',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(payload)
        });
    }

    /** Branche la fermeture (✕ / Annuler) et l'enregistrement des fenêtres d'édition du back-office. */
    function setupEditModals() {
        const modals = [
            ['editProductModal', 'btnCloseEditProductModal', 'btnCancelEditProduct'],
            ['editCategoryModal', 'btnCloseEditCatModal', 'btnCancelEditCat'],
            ['editStaffModal', 'btnCloseEditStaffModal', 'btnCancelEditStaff'],
            ['editPrinterModal', 'btnCloseEditPrinterModal', 'btnCancelEditPrinter']
        ];
        modals.forEach(([modalId, ...buttonIds]) => {
            buttonIds.forEach(buttonId => {
                const btn = document.getElementById(buttonId);
                if (btn) btn.addEventListener('click', () => document.getElementById(modalId).classList.remove('active'));
            });
        });

        document.getElementById('formEditProduct').addEventListener('submit', async (e) => {
            e.preventDefault();
            const id = document.getElementById('editProdId').value;
            const current = state.products.find(p => p.id === id) || {};
            const costRaw = document.getElementById('editProdCost').value;
            const res = await fetch(`/api/catalog/products/${id}`, {
                method: 'PUT',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    name: document.getElementById('editProdName').value.trim(),
                    categoryId: document.getElementById('editProdCat').value || current.categoryId,
                    price: parseFloat(document.getElementById('editProdPrice').value),
                    cost: costRaw === '' ? null : parseFloat(costRaw),
                    clearCost: costRaw === '' && current.cost != null,
                    taxRatePercent: parseFloat(document.getElementById('editProdTax').value),
                    description: current.description || '',
                    colorHex: current.colorHex || 'var(--primary)',
                    displayOrder: current.displayOrder || 0,
                    // isAvailable omis : modifier un plat ne doit pas lever une rupture (elle se gère en salle).
                    isActive: true,
                    isQuickKey: document.getElementById('editProdQuickKey').checked,
                    stationId: document.getElementById('editProdStation').value
                })
            });
            if (!res.ok) {
                showToast(await readApiError(res, t('admin.product_edit_error')), 'error');
                return;
            }
            if (!(await saveRecipeIfDirty(id)) || !(await saveOptionConsumptions())) return;
            const allergens = readEditAllergens();
            if (allergens.declared !== !!current.allergensDeclared || allergens.mask !== (current.allergenMask || 0)) {
                const ares = await fetch(`/api/catalog/products/${id}/allergens`, {
                    method: 'PUT',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ declared: allergens.declared, mask: allergens.mask, overridden: true })
                });
                if (!ares.ok) {
                    showToast(await readApiError(ares, t('admin.product_edit_error')), 'error');
                    return;
                }
            }
            elements.editProductModal.classList.remove('active');
            showToast(t('admin.product_updated_toast'), 'success');
            state.gridLayouts = {};
            await loadCatalogData();
            await loadAdminCatalog();
        });

        document.getElementById('formEditCategory').addEventListener('submit', async (e) => {
            e.preventDefault();
            const id = document.getElementById('editCatId').value;
            const current = state.categories.find(c => c.id === id) || {};
            const res = await fetch(`/api/catalog/categories/${encodeURIComponent(id)}`, {
                method: 'PUT',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    name: document.getElementById('editCatName').value.trim(),
                    colorHex: document.getElementById('editCatColor').value,
                    displayOrder: current.displayOrder || 0,
                    iconName: current.iconName || null,
                    isActive: true,
                    preparationStationId: document.getElementById('editCatStation').value
                })
            });
            if (!res.ok) {
                showToast(await readApiError(res, t('admin.category_edit_error')), 'error');
                return;
            }
            elements.editCategoryModal.classList.remove('active');
            showToast(t('admin.category_updated_toast'), 'success');
            await loadCatalogData();
        });

        document.getElementById('formEditStaff').addEventListener('submit', async (e) => {
            e.preventDefault();
            const id = document.getElementById('editStaffId').value;
            const pin = document.getElementById('editStaffPin').value.trim();
            if (pin && !/^\d{4,6}$/.test(pin)) {
                showToast(t('admin.staff_pin_length_warning'), 'warning');
                return;
            }
            const res = await fetch(`/api/staff/${id}`, {
                method: 'PUT',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    name: document.getElementById('editStaffName').value.trim(),
                    role: document.getElementById('editStaffRole').value,
                    pin: pin || null,
                    isActive: true
                })
            });
            if (!res.ok) {
                showToast(await readApiError(res, t('admin.staff_edit_error')), 'error');
                return;
            }
            document.getElementById('editStaffPin').value = '';
            elements.editStaffModal.classList.remove('active');
            showToast(t('admin.staff_updated_toast'), 'success');
            await loadAdminStaff();
        });

        document.getElementById('formEditPrinter').addEventListener('submit', async (e) => {
            e.preventDefault();
            const id = document.getElementById('editPrinterId').value;
            const current = (state.printers || []).find(p => p.id === id) || {};
            const res = await savePrinter(id, {
                ...printerToUpdatePayload(current),
                name: document.getElementById('editPrinterName').value.trim(),
                ipAddress: document.getElementById('editPrinterIp').value.trim(),
                port: parseInt(document.getElementById('editPrinterPort').value, 10) || 9100,
                hasCashDrawer: document.getElementById('editPrinterDrawer').checked,
                textMode: document.getElementById('editPrinterTextMode').checked
            });
            if (!res.ok) {
                showToast(await readApiError(res, t('admin.printer_edit_error')), 'error');
                return;
            }
            elements.editPrinterModal.classList.remove('active');
            showToast(t('admin.printer_updated_toast'), 'success');
            await loadAdminPrinters();
        });
    }

    function renderCategorySelectOptions() {
        elements.selectProductCat.innerHTML = '';
        state.categories.forEach(c => {
            const opt = document.createElement('option');
            opt.value = c.id;
            opt.textContent = c.name;
            elements.selectProductCat.appendChild(opt);
        });
    }

    // ==================== PIN KEYPAD ====================
    function setupPinKeypad() {
        document.querySelectorAll('.pin-keypad .btn-num[data-val]').forEach(btn => {
            btn.addEventListener('click', () => {
                if (state.pinInput.length < 6) {
                    state.pinInput += btn.getAttribute('data-val');
                    updatePinDots();
                    if (state.pinInput.length >= 4) {
                        validatePin();
                    }
                }
            });
        });

        elements.btnPinClear.addEventListener('click', () => {
            state.pinInput = '';
            updatePinDots();
        });

        elements.btnPinDel.addEventListener('click', () => {
            if (state.pinInput.length > 0) {
                state.pinInput = state.pinInput.substring(0, state.pinInput.length - 1);
                updatePinDots();
            }
        });
    }

    function updatePinDots() {
        for (let i = 0; i < 6; i++) {
            const dot = document.getElementById(`pinDot${i}`);
            if (dot) {
                dot.classList.toggle('filled', i < state.pinInput.length);
            }
        }
    }

    async function validatePin() {
        try {
            const res = await fetch('/api/auth/login', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ pin: state.pinInput })
            });
            const data = await res.json();
            if (data.success) {
                state.token = data.token;
                localStorage.setItem('pos_jwt_token', data.token);
                startPosHub();
                startKitchenHub();
                state.operator = { name: data.operatorName, role: data.role, id: data.operatorId };
                elements.currentOperatorName.textContent = data.operatorName;
                elements.currentOperatorRole.textContent = operatorRoleLabel(data.role);
                elements.pinLockModal.classList.remove('active');
                state.pinInput = '';
                updatePinDots();
                showToast(t('common.session_unlocked_toast', { name: data.operatorName }), 'success');

                // Recharge commande, plan de salle, KDS et admin avec le jeton tout juste obtenu
                await loadSessionData();
            } else {
                // 429 : message du serveur (localisé, avec le délai) ; autre échec : PIN invalide.
                showToast(res.status === 429 && data.errorMessage ? data.errorMessage : t('common.pin_invalid_toast'), 'error');
                state.pinInput = '';
                updatePinDots();
            }
        } catch (err) {
            showToast(t('common.pin_validation_error_toast'), 'error');
        }
    }

    // ==================== TOUCH GRID EDITOR (US2 & US3 & US5) ====================
    function setupAdminGridEditorListeners() {
        if (elements.selectAdminGridCat) {
            elements.selectAdminGridCat.addEventListener('change', async (e) => {
                state.activeAdminGridPage = 0;
                await renderAdminGridEditor(e.target.value, 0);
            });
        }

        if (elements.btnResetGridLayout) {
            elements.btnResetGridLayout.addEventListener('click', async () => {
                if (state.activeAdminGridCategory) {
                    await resetAdminGridLayout(state.activeAdminGridCategory);
                }
            });
        }

        if (elements.selectGridDimensionsPreset) {
            elements.selectGridDimensionsPreset.addEventListener('change', (e) => {
                const val = e.target.value;
                if (val === 'custom') {
                    if (elements.customDimensionsInputs) elements.customDimensionsInputs.style.display = 'flex';
                } else {
                    if (elements.customDimensionsInputs) elements.customDimensionsInputs.style.display = 'none';
                    const parts = val.split('x').map(Number);
                    if (elements.inputGridCols) elements.inputGridCols.value = parts[0];
                    if (elements.inputGridRows) elements.inputGridRows.value = parts[1];
                }
            });
        }

        if (elements.btnApplyGridDimensions) {
            elements.btnApplyGridDimensions.addEventListener('click', async () => {
                const categoryId = state.activeAdminGridCategory;
                const cols = parseInt(elements.inputGridCols ? elements.inputGridCols.value : '4') || 4;
                const rows = parseInt(elements.inputGridRows ? elements.inputGridRows.value : '4') || 4;
                const applyAll = elements.checkApplyAllGridDimensions ? elements.checkApplyAllGridDimensions.checked : false;

                try {
                    const res = await fetch('/api/grid-layouts/dimensions', {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({
                            categoryId: categoryId,
                            columnsCount: cols,
                            rowsCount: rows,
                            applyToAllCategories: applyAll
                        })
                    });

                    if (res.ok) {
                        const updatedList = await res.json();
                        updatedList.forEach(l => {
                            const cacheKey = `${l.categoryId}_page_${l.pageIndex}`;
                            state.gridLayouts[cacheKey] = l;
                            localStorage.setItem(`grid_layout_${l.categoryId}_page_${l.pageIndex}`, JSON.stringify(l));
                        });

                        showToast(t('admin.grid_format_applied_toast', { cols, rows }), 'success');
                        await renderAdminGridEditor(categoryId, state.activeAdminGridPage);
                        if (state.activeCategory === categoryId || applyAll) {
                            await renderProductsGrid();
                        }
                    } else {
                        showToast(t('admin.grid_format_change_error'), 'error');
                    }
                } catch (err) {
                    console.error('Erreur changement format:', err);
                    showToast(t('admin.grid_format_change_network_error'), 'error');
                }
            });
        }
    }

    async function loadAdminGridEditor() {
        if (!elements.selectAdminGridCat) return;
        elements.selectAdminGridCat.innerHTML = '';

        // Add 'Entire Menu' option
        const allOpt = document.createElement('option');
        allOpt.value = 'ALL';
        allOpt.textContent = t('admin.grid_all_menu_option');
        elements.selectAdminGridCat.appendChild(allOpt);

        state.categories.forEach(cat => {
            const opt = document.createElement('option');
            opt.value = cat.id;
            opt.textContent = `${getCategoryIcon(cat.iconName || cat.name.toLowerCase())} ${cat.name}`;
            elements.selectAdminGridCat.appendChild(opt);
        });

        if (!state.activeAdminGridCategory) {
            state.activeAdminGridCategory = 'ALL';
        }
        elements.selectAdminGridCat.value = state.activeAdminGridCategory;
        await renderAdminGridEditor(state.activeAdminGridCategory, state.activeAdminGridPage);
    }

    function renderAdminGridPageTabs(categoryId, activePage, totalPages) {
        if (!elements.adminGridPageTabs) return;
        elements.adminGridPageTabs.innerHTML = '';

        for (let p = 0; p < totalPages; p++) {
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = `btn-admin-page-tab ${p === activePage ? 'active' : ''}`;
            btn.textContent = t('admin.grid_page_tab', { number: p + 1 });
            btn.addEventListener('click', async () => {
                state.activeAdminGridPage = p;
                await renderAdminGridEditor(categoryId, p);
            });
            elements.adminGridPageTabs.appendChild(btn);
        }

        const addBtn = document.createElement('button');
        addBtn.type = 'button';
        addBtn.className = 'btn-admin-add-page';
        addBtn.innerHTML = t('admin.grid_add_page_btn');
        addBtn.title = t('admin.grid_add_page_title');
        addBtn.addEventListener('click', async () => {
            await addNewGridPage(categoryId, totalPages);
        });
        elements.adminGridPageTabs.appendChild(addBtn);
    }

    async function addNewGridPage(categoryId, currentTotalPages) {
        const newPageIndex = currentTotalPages;
        const layout = await loadGridLayout(categoryId, 0);
        const cols = (layout && layout.columnsCount) || 4;
        const rows = (layout && layout.rowsCount) || 4;
        const total = cols * rows;

        const emptySlots = [];
        for (let i = 0; i < total; i++) {
            emptySlots.push({
                rowIndex: Math.floor(i / cols),
                columnIndex: i % cols,
                productId: null,
                customLabel: null,
                customColorHex: null
            });
        }
        await saveAdminGridLayout(categoryId, newPageIndex, cols, rows, emptySlots);
        state.activeAdminGridPage = newPageIndex;
        await renderAdminGridEditor(categoryId, newPageIndex);
        showToast(t('admin.grid_page_added_toast', { number: newPageIndex + 1 }), 'success');
    }

    async function renderAdminGridEditor(categoryId, pageIndex = 0) {
        if (!categoryId || !elements.adminMatrixGrid) return;
        state.activeAdminGridCategory = categoryId;
        state.activeAdminGridPage = pageIndex;
        const layout = await loadGridLayout(categoryId, pageIndex);
        if (!layout) return;

        const totalPages = layout.totalPages || 1;
        renderAdminGridPageTabs(categoryId, pageIndex, totalPages);

        const cols = layout.columnsCount || 4;
        const rows = layout.rowsCount || 4;

        if (elements.inputGridCols) elements.inputGridCols.value = cols;
        if (elements.inputGridRows) elements.inputGridRows.value = rows;

        const presetKey = `${cols}x${rows}`;
        if (elements.selectGridDimensionsPreset) {
            if (['3x3', '4x4', '5x4', '5x5', '6x4', '6x5'].includes(presetKey)) {
                elements.selectGridDimensionsPreset.value = presetKey;
                if (elements.customDimensionsInputs) elements.customDimensionsInputs.style.display = 'none';
            } else {
                elements.selectGridDimensionsPreset.value = 'custom';
                if (elements.customDimensionsInputs) elements.customDimensionsInputs.style.display = 'flex';
            }
        }

        if (elements.adminGridLayoutVersion) {
            elements.adminGridLayoutVersion.textContent = t('admin.grid_layout_version_value', { cols, rows, page: pageIndex + 1, total: totalPages, version: layout.version || 1 });
        }

        elements.adminMatrixGrid.innerHTML = '';
        elements.adminMatrixGrid.style.gridTemplateColumns = `repeat(${cols}, 1fr)`;
        elements.adminMatrixGrid.style.gridTemplateRows = `repeat(${rows}, 1fr)`;

        const totalSlots = cols * rows;
        const sortedSlots = [...layout.slots].sort((a, b) => a.slotIndex - b.slotIndex);

        for (let i = 0; i < totalSlots; i++) {
            const row = Math.floor(i / cols);
            const col = i % cols;
            const slot = sortedSlots.find(s => s.rowIndex === row && s.columnIndex === col) || {
                rowIndex: row,
                columnIndex: col,
                slotIndex: i,
                productId: null
            };

            const slotEl = document.createElement('div');
            slotEl.className = 'admin-grid-slot';
            slotEl.dataset.row = row;
            slotEl.dataset.col = col;

            const prod = slot.productId ? (state.products.find(p => p.id === slot.productId) || slot.product) : null;

            if (prod && !slot.isDisabled) {
                const color = slot.customColorHex || prod.colorHex;
                if (color) slotEl.style.borderTop = `4px solid ${color}`;
                slotEl.draggable = true;

                const displayName = slot.customLabel || prod.name;
                slotEl.innerHTML = `
                    <div class="admin-slot-header">
                        <span class="admin-slot-coord">[P${pageIndex + 1}:${row + 1},${col + 1}]</span>
                        <span class="product-badge-station" style="font-size:0.6rem;">${escapeHtml(prod.preparationStationId || 'HOT')}</span>
                    </div>
                    <div class="admin-slot-title">${escapeHtml(displayName)}</div>
                    <div class="admin-slot-actions">
                        <button type="button" class="btn-slot-icon btn-edit-slot-trigger" title="${t('admin.grid_slot_customize_title')}">✏️</button>
                        <button type="button" class="btn-slot-icon delete btn-del-slot-trigger" title="${t('admin.grid_slot_release_title')}">✕</button>
                    </div>
                `;

                slotEl.querySelector('.btn-edit-slot-trigger').addEventListener('click', (e) => {
                    e.stopPropagation();
                    openEditSlotModal(row, col, slot);
                });

                slotEl.querySelector('.btn-del-slot-trigger').addEventListener('click', async (e) => {
                    e.stopPropagation();
                    await unassignSlot(categoryId, row, col);
                });

                slotEl.addEventListener('dragstart', (e) => {
                    state.draggedSlot = { categoryId, pageIndex, row, col };
                    e.dataTransfer.setData('text/plain', JSON.stringify({ type: 'SLOT', categoryId, pageIndex, row, col }));
                    slotEl.classList.add('dragging');
                });

                slotEl.addEventListener('dragend', () => {
                    state.draggedSlot = null;
                    slotEl.classList.remove('dragging');
                });
            } else {
                slotEl.classList.add('empty-slot');
                slotEl.innerHTML = `
                    <span class="admin-slot-coord" style="position:absolute; top:4px; inset-inline-start:6px;">[P${pageIndex + 1}:${row + 1},${col + 1}]</span>
                    <span style="color:var(--text-dim); font-size:0.8rem; font-weight:600;">${t('admin.grid_slot_assign_label')}</span>
                `;
                slotEl.addEventListener('click', () => {
                    openEditSlotModal(row, col, slot);
                });
            }

            // Drag and Drop dropzone behavior
            slotEl.addEventListener('dragover', (e) => {
                e.preventDefault();
                slotEl.classList.add('drag-over');
            });

            slotEl.addEventListener('dragleave', () => {
                slotEl.classList.remove('drag-over');
            });

            slotEl.addEventListener('drop', async (e) => {
                e.preventDefault();
                slotEl.classList.remove('drag-over');

                if (state.draggedSlot) {
                    const { row: sRow, col: sCol } = state.draggedSlot;
                    if (sRow === row && sCol === col) return;

                    try {
                        const swapRes = await fetch('/api/grid-layouts/swap', {
                            method: 'POST',
                            headers: { 'Content-Type': 'application/json' },
                            body: JSON.stringify({
                                layoutId: layout.id,
                                sourceRow: sRow,
                                sourceCol: sCol,
                                targetRow: row,
                                targetCol: col
                            })
                        });
                        if (swapRes.ok) {
                            const updatedLayout = await swapRes.json();
                            const cacheKey = `${categoryId}_page_${pageIndex}`;
                            state.gridLayouts[cacheKey] = updatedLayout;
                            localStorage.setItem(`grid_layout_${categoryId}_page_${pageIndex}`, JSON.stringify(updatedLayout));
                            showToast(t('admin.grid_positions_swapped_toast'), 'success');
                            await renderAdminGridEditor(categoryId, pageIndex);
                            if (state.activeCategory === categoryId && state.activeGridPage === pageIndex) {
                                await renderProductsGrid();
                            }
                        }
                    } catch (err) {
                        showToast(t('admin.grid_swap_error'), 'error');
                    }
                } else if (state.draggedCatalogItem) {
                    const prod = state.draggedCatalogItem;
                    await assignProductToSlot(categoryId, row, col, prod.id);
                }
            });

            elements.adminMatrixGrid.appendChild(slotEl);
        }

        // Render available catalog list on right
        renderAdminCatalogListForGrid(categoryId, layout);
    }

    function renderAdminCatalogListForGrid(categoryId, layout) {
        if (!elements.adminCatalogListForGrid) return;
        elements.adminCatalogListForGrid.innerHTML = '';
        const categoryProducts = categoryId === 'ALL' ? state.products : state.products.filter(p => p.categoryId === categoryId);
        const placedProductIds = new Set(layout.slots.filter(s => s.productId).map(s => s.productId));

        categoryProducts.forEach(prod => {
            const isPlaced = placedProductIds.has(prod.id);
            const itemEl = document.createElement('div');
            itemEl.className = `admin-catalog-item-draggable ${isPlaced ? 'placed' : ''}`;
            itemEl.draggable = true;
            itemEl.innerHTML = `
                <div>
                    <div style="font-weight:700;">${escapeHtml(prod.name)}</div>
                    <div style="font-size:0.75rem; color:var(--text-muted);">${Number(prod.price).toFixed(2)} € • ${escapeHtml(prod.preparationStationId || 'HOT')}</div>
                </div>
                <span>${isPlaced ? t('admin.grid_catalog_placed_label') : '⠿'}</span>
            `;

            itemEl.addEventListener('dragstart', (e) => {
                state.draggedCatalogItem = prod;
                e.dataTransfer.setData('text/plain', JSON.stringify({ type: 'CATALOG_ITEM', productId: prod.id }));
            });

            itemEl.addEventListener('dragend', () => {
                state.draggedCatalogItem = null;
            });

            elements.adminCatalogListForGrid.appendChild(itemEl);
        });
    }

    function openEditSlotModal(row, col, slot) {
        if (!elements.editSlotModal) return;
        elements.editSlotRow.value = row;
        elements.editSlotCol.value = col;
        document.getElementById('editSlotModalTitle').textContent = t('admin.grid_edit_slot_title', { page: state.activeAdminGridPage + 1, row: row + 1, col: col + 1 });

        // Populate products select
        elements.selectSlotProduct.innerHTML = `<option value="">${t('admin.grid_slot_empty_option')}</option>`;
        const categoryProducts = state.products.filter(p => p.categoryId === state.activeAdminGridCategory);
        categoryProducts.forEach(prod => {
            const opt = document.createElement('option');
            opt.value = prod.id;
            opt.textContent = `${prod.name} (${Number(prod.price).toFixed(2)} €)`;
            if (slot && slot.productId === prod.id) {
                opt.selected = true;
            }
            elements.selectSlotProduct.appendChild(opt);
        });

        elements.inputSlotCustomLabel.value = (slot && slot.customLabel) || '';
        elements.inputSlotCustomColor.value = (slot && slot.customColorHex) || 'var(--primary)';

        elements.editSlotModal.classList.add('active');
    }

    async function assignProductToSlot(categoryId, row, col, productId) {
        const pageIndex = state.activeAdminGridPage;
        const layout = await loadGridLayout(categoryId, pageIndex);
        if (!layout) return;

        const updatedSlots = [...layout.slots];
        const existingIdx = updatedSlots.findIndex(s => s.rowIndex === row && s.columnIndex === col);
        const prod = state.products.find(p => p.id === productId);

        const newSlotItem = {
            rowIndex: row,
            columnIndex: col,
            productId: productId,
            customLabel: prod ? prod.name : null,
            customColorHex: prod ? prod.colorHex : null
        };

        if (existingIdx >= 0) {
            updatedSlots[existingIdx] = { ...updatedSlots[existingIdx], ...newSlotItem };
        } else {
            updatedSlots.push({
                ...newSlotItem,
                slotIndex: (row * (layout.columnsCount || 4)) + col,
                isDisabled: false
            });
        }

        await saveAdminGridLayout(categoryId, pageIndex, layout.columnsCount || 4, layout.rowsCount || 4, updatedSlots);
        showToast(t('admin.grid_item_assigned_toast'), 'success');
    }

    async function unassignSlot(categoryId, row, col) {
        const pageIndex = state.activeAdminGridPage;
        const layout = await loadGridLayout(categoryId, pageIndex);
        if (!layout) return;

        const updatedSlots = layout.slots.map(s => {
            if (s.rowIndex === row && s.columnIndex === col) {
                return {
                    ...s,
                    productId: null,
                    customLabel: null,
                    customColorHex: null,
                    product: null
                };
            }
            return s;
        });

        await saveAdminGridLayout(categoryId, pageIndex, layout.columnsCount || 4, layout.rowsCount || 4, updatedSlots);
        showToast(t('admin.grid_slot_released_toast'), 'info');
    }

    async function saveSlotCustomizationFromModal() {
        const categoryId = state.activeAdminGridCategory;
        const pageIndex = state.activeAdminGridPage;
        const row = parseInt(elements.editSlotRow.value);
        const col = parseInt(elements.editSlotCol.value);
        const productId = elements.selectSlotProduct.value || null;
        const customLabel = elements.inputSlotCustomLabel.value.trim() || null;
        const customColor = elements.inputSlotCustomColor.value || null;

        const layout = await loadGridLayout(categoryId, pageIndex);
        if (!layout) return;

        const updatedSlots = [...layout.slots];
        const existingIdx = updatedSlots.findIndex(s => s.rowIndex === row && s.columnIndex === col);

        const slotData = {
            rowIndex: row,
            columnIndex: col,
            productId: productId,
            customLabel: customLabel,
            customColorHex: customColor
        };

        if (existingIdx >= 0) {
            updatedSlots[existingIdx] = { ...updatedSlots[existingIdx], ...slotData };
        } else {
            updatedSlots.push({
                ...slotData,
                slotIndex: (row * (layout.columnsCount || 4)) + col,
                isDisabled: false
            });
        }

        await saveAdminGridLayout(categoryId, pageIndex, layout.columnsCount || 4, layout.rowsCount || 4, updatedSlots);
        elements.editSlotModal.classList.remove('active');
        showToast(t('admin.grid_slot_updated_toast'), 'success');
    }

    async function saveAdminGridLayout(categoryId, pageIndex, columnsCount, rowsCount, slots) {
        try {
            const payload = {
                categoryId: categoryId,
                pageIndex: pageIndex,
                columnsCount: columnsCount,
                rowsCount: rowsCount,
                slots: slots.map(s => ({
                    rowIndex: s.rowIndex,
                    columnIndex: s.columnIndex,
                    productId: s.productId,
                    customLabel: s.customLabel,
                    customColorHex: s.customColorHex
                }))
            };

            const res = await fetch('/api/grid-layouts', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(payload)
            });

            if (res.ok) {
                const saved = await res.json();
                const cacheKey = `${categoryId}_page_${pageIndex}`;
                state.gridLayouts[cacheKey] = saved;
                localStorage.setItem(`grid_layout_${categoryId}_page_${pageIndex}`, JSON.stringify(saved));
                await renderAdminGridEditor(categoryId, pageIndex);
                if (state.activeCategory === categoryId && state.activeGridPage === pageIndex) {
                    await renderProductsGrid();
                }
            } else {
                showToast(t('admin.grid_save_error'), 'error');
            }
        } catch (err) {
            console.error('Erreur sauvegarde grille:', err);
            showToast(t('admin.grid_save_network_error'), 'error');
        }
    }

    async function resetAdminGridLayout(categoryId) {
        const categoryProducts = state.products.filter(p => p.categoryId === categoryId);
        const slots = [];
        const cols = 4;
        const rows = 4;
        const total = cols * rows;

        for (let i = 0; i < total; i++) {
            const r = Math.floor(i / cols);
            const c = i % cols;
            const prod = i < categoryProducts.length ? categoryProducts[i] : null;
            slots.push({
                rowIndex: r,
                columnIndex: c,
                productId: prod ? prod.id : null,
                customLabel: null,
                customColorHex: null
            });
        }

        await saveAdminGridLayout(categoryId, state.activeAdminGridPage, cols, rows, slots);
        showToast(t('admin.grid_reset_toast'), 'success');
    }

    // ==================== REAL-TIME SIGNALR SYNC (US5) ====================
    // L'état des imprimantes est diffusé sur /hubs/pos (le reste de ce client écoute /hubs/kitchen).
    // Hub [Authorize] : démarré seulement une fois un jeton disponible (connexion ou renouvellement), et relancé si le démarrage a échoué.
    let posConnection = null;
    let posConnectionStarted = false;
    function startPosHub() {
        if (typeof signalR === 'undefined' || posConnectionStarted) return;
        const token = state.token || localStorage.getItem('pos_jwt_token');
        if (!token) return;
        if (!posConnection) {
            posConnection = new signalR.HubConnectionBuilder()
                .withUrl('/hubs/pos', { accessTokenFactory: () => state.token || localStorage.getItem('pos_jwt_token') || '' })
                .withAutomaticReconnect()
                .build();
            posConnection.on('OnReservationsChanged', () => {
                refreshNeeds();
                if (document.getElementById('bookingsView')?.classList.contains('active')) loadBookings();
                if (document.getElementById('floorPlanView')?.classList.contains('active')) loadFloorPlanData();
            });
            posConnection.on('OnProductAvailabilityChanged', (productId, isAvailable) => applyAvailability(productId, isAvailable));
            posConnection.on('OnAlertsChanged', () => {
                refreshNeeds();
                if (document.getElementById('tabAlerts')?.classList.contains('active')) loadAlertList();
            });
            posConnection.on('OnPrinterStatusChanged', (printerId, printerName, isOnline, pendingCount) => {
                showToast(isOnline
                    ? t('messages.printer_back_online', { name: printerName })
                    : t('messages.printer_offline', { name: printerName, count: pendingCount }), isOnline ? 'success' : 'warning');
                if (document.getElementById('adminPrintersList')?.offsetParent) loadAdminPrinters();
            });
        }
        posConnectionStarted = true;
        refreshNeeds();
        posConnection.start().catch(err => {
            posConnectionStarted = false; // sera retenté à la prochaine authentification
            console.log('SignalR hub /hubs/pos non connecté:', err);
        });
    }

    // Hub [Authorize] : les gestionnaires sont posés au chargement, la connexion démarre dès qu'un jeton existe (startKitchenHub).
    let kitchenConnection = null;
    let kitchenConnectionStarted = false;
    function startKitchenHub() {
        if (!kitchenConnection || kitchenConnectionStarted) return;
        if (!(state.token || localStorage.getItem('pos_jwt_token'))) return;
        kitchenConnectionStarted = true;
        kitchenConnection.start().catch(err => {
            kitchenConnectionStarted = false;
            console.log('SignalR hub non connecté (mode standalone):', err);
        });
    }

    function setupSignalR() {
        if (typeof signalR === 'undefined') return;
        try {
            const connection = new signalR.HubConnectionBuilder()
                .withUrl('/hubs/kitchen', { accessTokenFactory: () => state.token || localStorage.getItem('pos_jwt_token') || '' })
                .withAutomaticReconnect()
                .build();

            connection.on('OnGridLayoutUpdated', (layout) => {
                if (layout && layout.categoryId) {
                    const pageIndex = layout.pageIndex !== undefined ? layout.pageIndex : 0;
                    const cacheKey = `${layout.categoryId}_page_${pageIndex}`;
                    state.gridLayouts[cacheKey] = layout;
                    localStorage.setItem(`grid_layout_${layout.categoryId}_page_${pageIndex}`, JSON.stringify(layout));

                    if (state.activeCategory === layout.categoryId && state.activeGridPage === pageIndex) {
                        renderProductsGrid();
                    }
                    if (state.activeAdminGridCategory === layout.categoryId && state.activeAdminGridPage === pageIndex) {
                        renderAdminGridEditor(layout.categoryId, pageIndex);
                    }
                }
            });

            connection.on('ReceiveKitchenUpdate', () => {
                loadKdsData();
                refreshNeeds();
            });

            // Feature 019: Happy Hour Real-time Broadcast
            connection.on('OnHappyHourStatusChanged', (status) => {
                applyHappyHourStatus(status);
            });

            kitchenConnection = connection;
            startKitchenHub();
        } catch (e) {
            console.warn('SignalR initialisation passée:', e);
        }
    }

    // ==================== HAPPY HOUR LOGIC (FEATURE 019) ====================
    async function checkHappyHourStatus() {
        try {
            const res = await fetch(`/api/happy-hour/status?terminalId=${encodeURIComponent(state.terminalId || 'POS_MAIN')}`);
            if (res.ok) {
                const status = await res.json();
                await applyHappyHourStatus(status);
            }
        } catch (err) {
            console.warn('Erreur vérification statut Happy Hour:', err);
        }
    }

    async function applyHappyHourStatus(status) {
        state.happyHour.isActive = !!status.isActive;
        state.happyHour.isOverride = !!status.isOverride;
        state.happyHour.activeScheduleName = status.activeScheduleName || 'Happy Hour';
        state.happyHour.activeScheduleId = status.activeScheduleId || null;
        state.happyHour.appliesToTakeaway = !!status.appliesToTakeaway;

        if (status.isActive && status.currentWindow) {
            state.happyHour.remainingMinutes = status.currentWindow.remainingMinutes;
            showHappyHourBanner(status.activeScheduleName, status.currentWindow.remainingMinutes, status.isOverride);
            await fetchHappyHourPricingTable();
        } else {
            hideHappyHourBanner();
            state.happyHour.pricingTable = {};
            if (state.happyHour.countdownInterval) {
                clearInterval(state.happyHour.countdownInterval);
                state.happyHour.countdownInterval = null;
            }
        }
        renderProductsGrid();
        renderCart();
    }

    async function fetchHappyHourPricingTable() {
        try {
            const res = await fetch(`/api/happy-hour/pricing-table?terminalId=${encodeURIComponent(state.terminalId || 'POS_MAIN')}`);
            if (res.ok) {
                const data = await res.json();
                state.happyHour.pricingTable = {};
                if (data.items && Array.isArray(data.items)) {
                    data.items.forEach(item => {
                        state.happyHour.pricingTable[item.productId] = item;
                    });
                }
            }
        } catch (err) {
            console.warn('Erreur chargement grille tarifaire Happy Hour:', err);
        }
    }

    function showHappyHourBanner(title, remainingMinutes, isOverride) {
        if (!elements.happyHourBanner) return;
        elements.happyHourBanner.style.display = 'block';
        if (elements.hhBannerTitle) {
            elements.hhBannerTitle.textContent = isOverride ? t('common.hh_override_banner_title', { title: title.toUpperCase() }) : t('common.hh_active_banner_title', { title: title.toUpperCase() });
        }
        if (elements.hhBannerSubtitle) {
            elements.hhBannerSubtitle.textContent = isOverride ? t('common.hh_override_subtitle') : t('common.happy_hour_subtitle');
        }

        let secondsRemaining = Math.max(0, remainingMinutes * 60);
        updateCountdownDisplay(secondsRemaining);

        if (state.happyHour.countdownInterval) {
            clearInterval(state.happyHour.countdownInterval);
        }

        state.happyHour.countdownInterval = setInterval(() => {
            secondsRemaining--;
            if (secondsRemaining <= 0) {
                clearInterval(state.happyHour.countdownInterval);
                state.happyHour.countdownInterval = null;
                checkHappyHourStatus();
            } else {
                updateCountdownDisplay(secondsRemaining);
            }
        }, 1000);
    }

    function updateCountdownDisplay(totalSecs) {
        if (!elements.hhCountdownTime) return;
        const mins = Math.floor(totalSecs / 60);
        const secs = totalSecs % 60;
        elements.hhCountdownTime.textContent = `${String(mins).padStart(2, '0')}:${String(secs).padStart(2, '0')}`;
    }

    function hideHappyHourBanner() {
        if (elements.happyHourBanner) {
            elements.happyHourBanner.style.display = 'none';
        }
    }

    function setupHappyHourControls() {
        if (elements.btnHhOverrideQuickAction) {
            elements.btnHhOverrideQuickAction.addEventListener('click', () => {
                if (elements.hhOverrideModal) {
                    elements.inputHhPin.value = '';
                    elements.hhOverrideModal.classList.add('active');
                }
            });
        }

        if (elements.btnCloseHhOverrideModal) {
            elements.btnCloseHhOverrideModal.addEventListener('click', () => {
                if (elements.hhOverrideModal) elements.hhOverrideModal.classList.remove('active');
            });
        }

        if (elements.btnHhExtend30) {
            elements.btnHhExtend30.addEventListener('click', async () => {
                await handleHhOverride(30);
            });
        }

        if (elements.btnHhForce60) {
            elements.btnHhForce60.addEventListener('click', async () => {
                await handleHhOverride(60);
            });
        }

        if (elements.btnHhForceStop) {
            elements.btnHhForceStop.addEventListener('click', async () => {
                await handleHhStop();
            });
        }
    }

    async function handleHhOverride(durationMinutes) {
        const pin = elements.inputHhPin ? elements.inputHhPin.value.trim() : '';
        const reason = elements.inputHhReason?.value.trim() || 'Dérogation responsable'; // nf525-texte-fixe : motif envoyé au serveur et stocké dans HappyHourOverrideSession.Reason, jamais traduit

        if (!pin) {
            showToast(t('admin.hh_pin_required_warning'), 'warning');
            return;
        }

        try {
            const res = await fetch('/api/happy-hour/override/activate', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    terminalId: state.terminalId || 'POS_MAIN',
                    supervisorPin: pin,
                    durationMinutes: durationMinutes,
                    reason: reason
                })
            });

            if (res.ok) {
                const data = await res.json();
                showToast(data.message || t('admin.hh_extended_toast', { minutes: durationMinutes }), 'success');
                if (elements.hhOverrideModal) elements.hhOverrideModal.classList.remove('active');
                await checkHappyHourStatus();
            } else {
                const err = await res.json();
                showToast(err.message || t('admin.hh_override_denied_error'), 'error');
            }
        } catch (e) {
            console.error('Erreur forçage Happy Hour:', e);
            showToast(t('admin.hh_override_network_error'), 'error');
        }
    }

    async function handleHhStop() {
        const pin = elements.inputHhPin ? elements.inputHhPin.value.trim() : '';
        const reason = elements.inputHhReason?.value.trim() || 'Arrêt anticipé'; // nf525-texte-fixe : motif envoyé au serveur et stocké dans HappyHourOverrideSession.Reason, jamais traduit

        if (!pin) {
            showToast(t('admin.hh_pin_required_warning'), 'warning');
            return;
        }

        try {
            const res = await fetch('/api/happy-hour/override/stop', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    terminalId: state.terminalId || 'POS_MAIN',
                    supervisorPin: pin,
                    reason: reason
                })
            });

            if (res.ok) {
                showToast(t('admin.hh_stopped_toast'), 'info');
                if (elements.hhOverrideModal) elements.hhOverrideModal.classList.remove('active');
                await checkHappyHourStatus();
            } else {
                const err = await res.json();
                showToast(err.message || t('admin.hh_stop_denied_error'), 'error');
            }
        } catch (e) {
            console.error('Erreur arrêt Happy Hour:', e);
            showToast(t('admin.hh_stop_network_error'), 'error');
        }
    }

    // ==================== UTILS ====================
    function getCategoryIcon(name) {
        const map = {
            'salad': '🥗',
            'meat': '🥩',
            'pizza': '🍕',
            'cake': '🍰',
            'glass': '🍷'
        };
        return map[name] || '🏷️';
    }

    function getTableStatusClass(status) {
        if (typeof status === 'string') return status.toLowerCase();
        const map = ['free', 'occupied', 'billprinted', 'paid'];
        return map[status] || 'free';
    }

    function getTableStatusLabel(status) {
        if (status === 0 || status === 'Free') return t('floor.legend_free');
        if (status === 1 || status === 'Occupied') return t('floor.legend_occupied');
        if (status === 2 || status === 'BillPrinted' || status === 'BillRequested') return t('floor.legend_bill');
        if (status === 3 || status === 'Paid') return t('floor.legend_paid');
        return t('floor.legend_free');
    }

    /** Refus du serveur : son message (déjà traduit), sinon le texte de repli. */
    async function showServerError(res, fallbackKey) {
        const data = await res.json().catch(() => null);
        showToast(data?.message || t(fallbackKey), 'error');
    }

    function showToast(msg, type = 'info') {
        const toast = document.createElement('div');
        toast.className = `toast ${type}`;
        toast.textContent = msg;
        elements.toastContainer.appendChild(toast);
        setTimeout(() => toast.remove(), 3200);
    }

    // Start App
    init();
});

