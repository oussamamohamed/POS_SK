import Foundation

extension LocalPosAPI {
    /// Tests UI (`-UITestFailedPrintJob`) : une impression de ticket en échec sur l'imprimante, comme après cinq tentatives refusées.
    public func seedFailedPrintJob(printerId: UUID) throws {
        let job = try printQueue.enqueue(printerId: printerId, kind: .receipt, documentJson: "{}", openCashDrawer: false,
                                         duplicateOfDocumentId: nil, duplicateNumber: nil, now: Date())
        try db.run("UPDATE PrintJobs SET Status = ?, Attempts = 5, LastError = ? WHERE Id = ?",
                   [.integer(PrintJobStatus.failed.rawValue), .text("Connection refused"), .uuid(job.id)])
    }

    /// Carnet de démonstration (tests UI, `NeedsStore`) : une réservation à venir, une en retard, une sans table, une attente dépassée.
    public func seedDemoBookings() throws {
        let now = clock()
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        for r in [
            Reservation(guestName: "Martin", covers: 2, startsAtUtc: at(60), tableNumber: "T1", note: "Anniversaire", phone: "+33 6 12 34 56 78"),
            Reservation(guestName: "Petit", covers: 4, startsAtUtc: at(-30), tableNumber: "T2"),
            Reservation(guestName: "Durand", covers: 3, startsAtUtc: at(120)),
            Reservation(guestName: "Leroy", covers: 2, startsAtUtc: at(-20), isWaitlist: true, quoteMinutes: 10)
        ] { try reservationRepository.insert(r, now: now) }
    }
}
