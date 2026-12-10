import Foundation

// MARK: - Données d'amorçage (miroir de `Program.SeedDatabase`)

enum Seed {
    struct StaffRecord { var member: StaffMember; var pin: String }

    struct Bundle {
        var staff: [Seed.StaffRecord]
        var categories: [MenuCategory]
        var products: [Product]
        var tables: [DiningTable]
        var rooms: [HotelRoom]
        var printers: [Printer]
        var schedules: [HappyHourSchedule]
    }

    static func make() -> Bundle {
        let staff = [
            Seed.StaffRecord(member: StaffMember(name: "Alexandre Dupont (Manager)", role: .floorManager), pin: "1234"),
            Seed.StaffRecord(member: StaffMember(name: "Sophie Martin (Serveuse)", role: .waiter), pin: "2468"),
            Seed.StaffRecord(member: StaffMember(name: "Thomas Bernard (Chef)", role: .kitchenStaff), pin: "5678"),
            Seed.StaffRecord(member: StaffMember(name: "Admin Système", role: .admin), pin: "9999"),
        ]
        let categories = [
            MenuCategory(id: "CAT_STARTERS", name: "Entrées Fraîches", iconName: "salad", colorHex: "#2ECC71", displayOrder: 1),
            MenuCategory(id: "CAT_MAINS", name: "Plats & Grillades", iconName: "meat", colorHex: "#E74C3C", displayOrder: 2),
            MenuCategory(id: "CAT_PIZZAS", name: "Pizzas Artisanales", iconName: "pizza", colorHex: "#E67E22", displayOrder: 3),
            MenuCategory(id: "CAT_DESSERTS", name: "Desserts Maison", iconName: "cake", colorHex: "#9B59B6", displayOrder: 4),
            MenuCategory(id: "CAT_DRINKS", name: "Boissons & Vins", iconName: "glass", colorHex: "#3498DB", displayOrder: 5),
        ]
        let cooking = ModifierGroup(groupName: "Cuisson de la Viande", minSelections: 1, maxSelections: 1, isMandatory: true, isSingleChoice: true, options: [
            ModifierOption(name: "Bleu"), ModifierOption(name: "Saignant"), ModifierOption(name: "À Point", isDefault: true), ModifierOption(name: "Bien Cuit"),
        ])
        let extras = ModifierGroup(groupName: "Suppléments Gourmands", minSelections: 0, maxSelections: 2, options: [
            ModifierOption(name: "Double Cheddar Fondu", extraPrice: Money(cents: 250)),
            ModifierOption(name: "Bacon Croustillant", extraPrice: Money(cents: 200)),
            ModifierOption(name: "Œuf au Plat", extraPrice: Money(cents: 150)),
        ])
        let ipa = Product(name: "Bière Artisanale IPA 33cl", categoryId: "CAT_DRINKS", price: Money(cents: 600), taxRatePercent: 20, colorHex: "#2980B9", displayOrder: 1, isQuickKey: true, preparationStationId: "BAR", cost: Money(cents: 150))
        let products = [
            ipa,
            Product(name: "Burger Gourmet Rossini", categoryId: "CAT_MAINS", price: Money(cents: 1950), taxRatePercent: 10, colorHex: "#C0392B", displayOrder: 1, isQuickKey: true, preparationStationId: "HOT_KITCHEN", modifierGroups: [cooking, extras], cost: Money(cents: 520), allergenMask: 65, allergensDeclared: true),
            Product(name: "Pizza Margherita AOP", categoryId: "CAT_PIZZAS", price: Money(cents: 1250), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#D35400", displayOrder: 1, isQuickKey: true, preparationStationId: "HOT_KITCHEN", cost: Money(cents: 260), allergenMask: 0, allergensDeclared: true),
            Product(name: "Salade César Poulet", categoryId: "CAT_STARTERS", price: Money(cents: 1100), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#27AE60", displayOrder: 1, preparationStationId: "COLD", cost: Money(cents: 280)),
            Product(name: "Tartare de Saumon", categoryId: "CAT_STARTERS", price: Money(cents: 1350), taxRatePercent: 10, colorHex: "#16A085", displayOrder: 2, preparationStationId: "COLD", cost: Money(cents: 450)),
            Product(name: "Entrecôte 300g", categoryId: "CAT_MAINS", price: Money(cents: 2600), taxRatePercent: 10, colorHex: "#922B21", displayOrder: 2, preparationStationId: "GRILL", modifierGroups: [cooking], cost: Money(cents: 900)),
            Product(name: "Pizza 4 Fromages", categoryId: "CAT_PIZZAS", price: Money(cents: 1450), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#E59866", displayOrder: 2, preparationStationId: "HOT_KITCHEN", cost: Money(cents: 340)),
            Product(name: "Tiramisu Maison", categoryId: "CAT_DESSERTS", price: Money(cents: 750), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#8E44AD", displayOrder: 1, preparationStationId: "DESSERT", cost: Money(cents: 180)),
            Product(name: "Café Gourmand", categoryId: "CAT_DESSERTS", price: Money(cents: 850), taxRatePercent: 10, colorHex: "#6C3483", displayOrder: 2, isQuickKey: true, preparationStationId: "BAR", cost: Money(cents: 200)),
            Product(name: "Verre Bordeaux AOP 12cl", categoryId: "CAT_DRINKS", price: Money(cents: 550), taxRatePercent: 20, colorHex: "#7B241C", displayOrder: 2, preparationStationId: "BAR", cost: Money(cents: 140)),
            Product(name: "Eau Pétillante 50cl", categoryId: "CAT_DRINKS", price: Money(cents: 450), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#5DADE2", displayOrder: 3, preparationStationId: "BAR"),
        ]
        let tables = [("T1", 2), ("T2", 4), ("T3", 6), ("T4", 2), ("T5", 8), ("T6", 4), ("T7", 2), ("T8", 4)].map { DiningTable(tableNumber: $0.0, capacity: $0.1) }
        let rooms = [
            HotelRoom(roomNumber: "101", guestName: "Jean Dujardin", maxCreditLimit: Money(cents: 30000)),
            HotelRoom(roomNumber: "204", guestName: "Alexandre Dupont", maxCreditLimit: Money(cents: 60000)),
            HotelRoom(roomNumber: "305", guestName: "Sophie Marceau", maxCreditLimit: Money(cents: 45000)),
        ]
        let printers = [
            Printer(name: "Imprimante Caisse Comptoir", ipAddress: "192.168.1.200", openCashDrawerOnReceipt: true, assignedStationIds: ["RECEIPT"]),
            Printer(name: "Imprimante Cuisine Chaude", ipAddress: "192.168.1.201", assignedStationIds: ["HOT_KITCHEN", "GRILL"]),
            Printer(name: "Imprimante Bar & Boissons", ipAddress: "192.168.1.202", assignedStationIds: ["BAR"]),
        ]
        let schedules = [
            HappyHourSchedule(id: UUID(), name: "Afterwork Standard", daysOfWeek: [1, 2, 3, 4, 5], startTime: "17:00", endTime: "20:00", priceRules: [
                HappyHourRule(targetType: .product, targetId: ipa.id.uuidString.lowercased(), targetName: ipa.name, pricingMode: .fixedPrice, fixedPrice: Money(cents: 500)),
                HappyHourRule(targetType: .category, targetId: "CAT_DRINKS", targetName: "Boissons & Vins", pricingMode: .percentageDiscount, discountPercent: 20),
            ]),
        ]
        return Bundle(staff: staff, categories: categories, products: products, tables: tables, rooms: rooms, printers: printers, schedules: schedules)
    }
}
