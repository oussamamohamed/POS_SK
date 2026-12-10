import SwiftUI
import PosKit

/// Section Fiscal (NF525) : rapports X et Z, vérification des chaînes, clôtures de période, archives, duplicata, export FEC.
/// Les cartes autres que les rapports et la réimpression sont dans `FiscalArchiveCards.swift`.
struct FiscalScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsZ = false
    @State private var receiptIdentifier = ""

    var body: some View {
        let fiscal = model.fiscal
        HStack(alignment: .top, spacing: 24) {
            ScrollView {
                if let report = fiscal.report {
                    FiscalSlip(report: report, isSealed: fiscal.isSealed, duplicateNumber: fiscal.lastDuplicateNumber)
                        .padding(.vertical, 24)
                } else {
                    ProgressView().padding(60)
                }
            }
            .frame(maxWidth: .infinity)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    reportsCard
                    ChainVerificationCard()
                    PeriodClosuresCard()
                    ArchivesCard()
                    reprintCard
                    FecExportCard()
                    Spacer()
                }
            }
            .frame(width: 360)
        }
        .padding(24)
        .task {
            await fiscal.loadLatest()
            await fiscal.loadPeriodClosures()
            await fiscal.loadArchives()
            await model.settingsStore.load()
        }
        .confirmationDialog("fiscal.confirm_z_dialog_title", isPresented: $confirmsZ, titleVisibility: .visible) {
            Button("fiscal.confirm_z_button", role: .destructive) { Task { await fiscal.executeZ() } }
                .accessibilityIdentifier("fiscal.confirmZ")
        } message: {
            Text("fiscal.confirm_z_message")
        }
    }

    @ViewBuilder private var reportsCard: some View {
        let fiscal = model.fiscal
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("fiscal.reports_title", systemImage: "doc.text").font(.headline)
                    Spacer()
                    if let cert = model.settingsStore.settings?.certificateNumber, !cert.isEmpty {
                        Label(String(localized: "fiscal.cert_badge \(cert)"), systemImage: "checkmark.seal.fill")
                            .font(.caption.bold())
                            .foregroundStyle(Color.green)
                            .accessibilityIdentifier("fiscal.certificateBadge")
                    } else {
                        Label("fiscal.cert_pending", systemImage: "hourglass")
                            .font(.caption.bold())
                            .foregroundStyle(Color.orange)
                            .accessibilityIdentifier("fiscal.certificateBadge")
                    }
                }
                Text("fiscal.x_z_explanation")
                    .font(.subheadline).foregroundStyle(Theme.inkMuted)
                ActionButton(title: String(localized: "fiscal.preview_x_button"), systemImage: "eye", kind: .tonal) {
                    Task { await fiscal.previewX() }
                }
                .accessibilityIdentifier("fiscal.previewX")
                if fiscal.report != nil {
                    if fiscal.isSealed {
                        ActionButton(title: String(localized: "fiscal.reprint_z"), systemImage: "printer", kind: .tonal) {
                            Task { await fiscal.reprintZ() }
                        }
                        .accessibilityIdentifier("fiscal.reprintZ")
                    } else {
                        ActionButton(title: String(localized: "fiscal.print_x_report"), systemImage: "printer", kind: .tonal) {
                            Task { await fiscal.printX() }
                        }
                        .accessibilityIdentifier("fiscal.printX")
                    }
                }
                ActionButton(title: String(localized: "fiscal.execute_z_button"), systemImage: "lock.doc", isLoading: fiscal.isWorking, kind: .danger) {
                    confirmsZ = true
                }
                .accessibilityIdentifier("fiscal.executeZ")
            }
        }
    }

    @ViewBuilder private var reprintCard: some View {
        let fiscal = model.fiscal
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label("fiscal.reprint_receipt_title", systemImage: "doc.text.magnifyingglass").font(.headline)
                Text("fiscal.reprint_receipt_subtitle")
                    .font(.subheadline).foregroundStyle(Theme.inkMuted)
                HStack {
                    TextField("fiscal.reprint_receipt_placeholder", text: $receiptIdentifier)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("fiscal.reprintReceiptInput")
                    ActionButton(title: String(localized: "fiscal.reprint_receipt_btn"), systemImage: "printer", isLoading: fiscal.isWorking, kind: .primary) {
                        Task {
                            let trimmed = receiptIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                await fiscal.reprintReceipt(receiptIdentifier: trimmed)
                            }
                        }
                    }
                    .accessibilityIdentifier("fiscal.reprintReceiptBtn")
                }
            }
        }
    }
}

/// Ticket de rapport au format « imprimante thermique ».
struct FiscalSlip: View {
    let report: FiscalReport
    let isSealed: Bool
    var duplicateNumber: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let dup = duplicateNumber {
                Text(String(localized: "fiscal.duplicate_banner \(dup)"))
                    .font(.caption.bold())
                    .padding(6)
                    .frame(maxWidth: .infinity)
                    .background(Color.orange.opacity(0.2))
                    .foregroundStyle(Color.orange)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("slip.duplicateBanner")
            }
            Text(isSealed ? "fiscal.slip_title_z \(report.closureSequence ?? 1)" : "fiscal.slip_title_x")
                .font(.headline.monospaced())
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("slip.title")
            dashed
            line(String(localized: "common.field_terminal"), report.terminalId ?? "—")
            if let start = report.periodStartUtc {
                line(String(localized: "fiscal.slip_period_start"), Self.dateText(start))
            }
            line(String(localized: "fiscal.slip_date_label"), Self.dateText(report.closedAtUtc ?? report.periodEndUtc ?? Date()))
            if let manager = report.managerName {
                line(String(localized: "fiscal.slip_manager"), manager)
            }
            line(String(localized: "fiscal.slip_tickets_label"), "\(report.receiptCount)")
            dashed
            line(String(localized: "fiscal.slip_total_ttc_label"), report.totalSalesTtc.formatted, bold: true)
                .accessibilityIdentifier("slip.totalTtc")
            line(String(localized: "fiscal.slip_total_ht_label"), report.totalSalesHt.formatted)
            ForEach(report.sortedVat, id: \.rate) { vat in
                line(String(localized: "fiscal.slip_vat_row \(Double(vat.rate)?.formatted() ?? vat.rate)"), vat.amount.formatted)
            }
            dashed
            ForEach(report.sortedPayments, id: \.method) { payment in
                line(payment.method, payment.amount.formatted)
            }
            dashed
            line(String(localized: "fiscal.slip_perpetual_label"), report.perpetualGrandTotal.formatted)
            if let yearTotal = report.fiscalYearTotal { line(String(localized: "fiscal.slip_fiscal_year_label"), yearTotal.formatted) }
            detailRows
            VStack(alignment: .leading, spacing: 4) {
                Text("fiscal.slip_signature_label").font(.caption.monospaced())
                Text(report.signatureHash ?? String(localized: "fiscal.slip_hash_pending")).font(.caption2.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("slip.hash")
            }
            Label(isSealed ? "fiscal.slip_sealed_status" : "fiscal.slip_unsealed_status", systemImage: isSealed ? "checkmark.seal.fill" : "info.circle")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isSealed ? .green : .blue)
                .padding(.top, 6)
                .accessibilityIdentifier("slip.status")
        }
        .padding(24)
        .frame(maxWidth: 440)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }

    private static func dateText(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .standard) }

    /// Articles par catégorie, pourboires, remises et annulations, caisse : même contenu que le ticket imprimé (`ReportPrintData`).
    @ViewBuilder private var detailRows: some View {
        if let details = report.details {
            if !details.categories.isEmpty {
                dashed
                heading("fiscal.slip_items_title")
                if details.hasGlobalDiscount {
                    Text("fiscal.slip_items_before_discount").font(.caption.monospaced()).foregroundStyle(Theme.inkMuted)
                }
                ForEach(Array(details.categories.enumerated()), id: \.offset) { _, group in
                    Text(group.categoryName ?? String(localized: "fiscal.slip_other_category")).font(.subheadline.monospaced().bold())
                    ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                        line("\(item.quantity)x \(item.productName)", Money(cents: item.totalTtcCents).formatted)
                    }
                    line(String(localized: "fiscal.slip_subtotal"), Money(cents: group.subtotalTtcCents).formatted)
                }
            }
            if details.totalTipsCents > 0 {
                dashed
                heading("fiscal.slip_tips_title")
                ForEach(Array(details.tips.enumerated()), id: \.offset) { _, tip in
                    line(tip.serverName ?? String(localized: "fiscal.slip_unknown_server"), Money(cents: tip.tipCents).formatted)
                }
                line(String(localized: "fiscal.slip_tips_total"), Money(cents: details.totalTipsCents).formatted, bold: true)
            }
            if let a = details.activity, a.discountsCents > 0 || a.compsCents > 0 || a.voidCount > 0 || (a.simulationCount ?? 0) > 0 {
                dashed
                heading("fiscal.slip_activity_title")
                if a.discountsCents > 0 { line(String(localized: "fiscal.slip_discounts"), Money(cents: a.discountsCents).formatted) }
                if a.compsCents > 0 { line(String(localized: "fiscal.slip_comps"), Money(cents: a.compsCents).formatted) }
                if a.voidCount > 0 { line(String(localized: "fiscal.slip_voids \(a.voidCount)"), Money(cents: a.voidCents).formatted) }
                if let count = a.simulationCount, count > 0 { line(String(localized: "fiscal.slip_simulation \(count)"), Money(cents: a.simulationCents ?? 0).formatted) }
            }
        }
        if let cash = report.details?.cash.map({ CashZSummary(floatCents: $0.floatCents, countedCents: $0.countedCents, varianceCents: $0.varianceCents) }) ?? report.cash {
            dashed
            heading("fiscal.slip_cash_title")
            line(String(localized: "fiscal.slip_cash_float"), Money(cents: cash.floatCents).formatted)
            line(String(localized: "fiscal.slip_cash_expected"), Money(cents: cash.countedCents - cash.varianceCents).formatted)
            line(String(localized: "fiscal.slip_cash_counted"), Money(cents: cash.countedCents).formatted)
            line(String(localized: "fiscal.slip_cash_variance"), Money(cents: cash.varianceCents).formatted, bold: true)
        }
    }

    private func heading(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.subheadline.monospaced().bold()).frame(maxWidth: .infinity)
    }

    private var dashed: some View {
        Line().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(Theme.inkMuted).frame(height: 1)
    }

    private func line(_ label: String, _ value: String, bold: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().environment(\.layoutDirection, .leftToRight)
        }
        .font(bold ? .headline.monospaced() : .subheadline.monospaced())
        .accessibilityElement(children: .combine)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}
