using Microsoft.EntityFrameworkCore;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;

namespace RestaurantPos.Infrastructure.Persistence;

public class AppDbContext : DbContext
{
    public DbSet<User> Users => Set<User>();
    public DbSet<Product> Products => Set<Product>();
    public DbSet<Reservation> Reservations => Set<Reservation>();
    public DbSet<Ingredient> Ingredients => Set<Ingredient>();
    public DbSet<RecipeLine> RecipeLines => Set<RecipeLine>();
    public DbSet<StockMovement> StockMovements => Set<StockMovement>();
    public DbSet<ModifierOptionConsumption> ModifierOptionConsumptions => Set<ModifierOptionConsumption>();
    public DbSet<CashSession> CashSessions => Set<CashSession>();
    public DbSet<CashMovement> CashMovements => Set<CashMovement>();
    public DbSet<CashCount> CashCounts => Set<CashCount>();
    public DbSet<AlertRule> AlertRules => Set<AlertRule>();
    public DbSet<Alert> Alerts => Set<Alert>();
    public DbSet<Category> Categories => Set<Category>();
    public DbSet<TaxRate> TaxRates => Set<TaxRate>();
    public DbSet<DiningTable> DiningTables => Set<DiningTable>();
    public DbSet<ProductModifierGroup> ModifierGroups => Set<ProductModifierGroup>();
    public DbSet<ProductModifierOption> ModifierOptions => Set<ProductModifierOption>();
    public DbSet<KitchenTicket> KitchenTickets => Set<KitchenTicket>();
    public DbSet<KitchenTicketItem> KitchenTicketItems => Set<KitchenTicketItem>();
    public DbSet<FiscalReceipt> FiscalReceipts => Set<FiscalReceipt>();
    public DbSet<PaymentTender> PaymentTenders => Set<PaymentTender>();
    public DbSet<FiscalReceiptLine> FiscalReceiptLines => Set<FiscalReceiptLine>();
    public DbSet<DailyFiscalClosure> DailyFiscalClosures => Set<DailyFiscalClosure>();
    public DbSet<Order> Orders => Set<Order>();
    public DbSet<OrderItem> OrderItems => Set<OrderItem>();
    public DbSet<TransactionJournalEntry> JournalEntries => Set<TransactionJournalEntry>();
    public DbSet<OutboxSyncMessage> OutboxMessages => Set<OutboxSyncMessage>();
    public DbSet<PrinterConfiguration> PrinterConfigurations => Set<PrinterConfiguration>();
    public DbSet<TerminalLayoutProfile> TerminalLayoutProfiles => Set<TerminalLayoutProfile>();

    // Hospitality Feature DbSets
    public DbSet<HotelRoomResident> HotelRooms => Set<HotelRoomResident>();
    public DbSet<RoomFolioCharge> RoomFolioCharges => Set<RoomFolioCharge>();
    public DbSet<TableTransferLog> TableTransferLogs => Set<TableTransferLog>();
    public DbSet<OrderDiscountAudit> OrderDiscountAudits => Set<OrderDiscountAudit>();
    public DbSet<OrderLineVoid> OrderLineVoids => Set<OrderLineVoid>();
    public DbSet<OrderLineVoidRequest> OrderLineVoidRequests => Set<OrderLineVoidRequest>();
    public DbSet<IdempotentRequest> IdempotentRequests => Set<IdempotentRequest>();
    public DbSet<GridLayout> GridLayouts => Set<GridLayout>();
    public DbSet<GridSlot> GridSlots => Set<GridSlot>();
    public DbSet<HeldOrder> HeldOrders => Set<HeldOrder>();
    public DbSet<CustomerCreditVoucher> CustomerCreditVouchers => Set<CustomerCreditVoucher>();
    public DbSet<RestaurantSettings> RestaurantSettings => Set<RestaurantSettings>();
    public DbSet<FiscalPeriodClosure> PeriodClosures => Set<FiscalPeriodClosure>();
    public DbSet<FiscalArchive> FiscalArchives => Set<FiscalArchive>();

    // Happy Hour Pricing DbSets
    public DbSet<HappyHourSchedule> HappyHourSchedules => Set<HappyHourSchedule>();
    public DbSet<HappyHourPriceRule> HappyHourPriceRules => Set<HappyHourPriceRule>();
    public DbSet<HappyHourOverrideSession> HappyHourOverrideSessions => Set<HappyHourOverrideSession>();

    // Appairage des postes
    public DbSet<Device> Devices => Set<Device>();
    public DbSet<DevicePairingCode> DevicePairingCodes => Set<DevicePairingCode>();
    public DbSet<PrintJob> PrintJobs => Set<PrintJob>();

    public AppDbContext(DbContextOptions<AppDbContext> options) : base(options)
    {
    }

    // SQLite ne sait ni comparer ni trier des DateTimeOffset : on les stocke en texte au format qu'EF écrivait déjà,
    // ramené en UTC, pour que l'ordre du texte soit celui du temps. Les données existantes (UTC) se relisent à l'identique.
    protected override void ConfigureConventions(ModelConfigurationBuilder configurationBuilder)
    {
        configurationBuilder.Properties<DateTimeOffset>().HaveConversion<UtcTextDateTimeOffsetConverter>();
    }

    private sealed class UtcTextDateTimeOffsetConverter : Microsoft.EntityFrameworkCore.Storage.ValueConversion.ValueConverter<DateTimeOffset, string>
    {
        public UtcTextDateTimeOffsetConverter()
            : base(
                v => v.ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss.FFFFFFFzzz", System.Globalization.CultureInfo.InvariantCulture),
                v => DateTimeOffset.Parse(v, System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None))
        {
        }
    }

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        base.OnModelCreating(modelBuilder);

        modelBuilder.Entity<GridLayout>(entity =>
        {
            entity.HasKey(g => g.Id);
            entity.Property(g => g.CategoryId).HasMaxLength(32).IsRequired();
            entity.Property(g => g.Name).HasMaxLength(64).IsRequired();
            entity.HasMany(g => g.Slots).WithOne(s => s.GridLayout).HasForeignKey(s => s.GridLayoutId).OnDelete(DeleteBehavior.Cascade);
            entity.HasIndex(g => new { g.CategoryId, g.PageIndex }).IsUnique();
        });

        modelBuilder.Entity<GridSlot>(entity =>
        {
            entity.HasKey(s => s.Id);
            entity.Property(s => s.ProductId).HasMaxLength(32);
            entity.Property(s => s.CustomLabel).HasMaxLength(64);
            entity.Property(s => s.CustomColorHex).HasMaxLength(16);
            entity.HasOne(s => s.Product).WithMany().HasForeignKey(s => s.ProductId).OnDelete(DeleteBehavior.SetNull);
            entity.HasIndex(s => new { s.GridLayoutId, s.RowIndex, s.ColumnIndex }).IsUnique();
        });

        modelBuilder.Entity<User>(entity =>
        {
            entity.HasKey(u => u.Id);
            entity.Property(u => u.Name).HasMaxLength(64).IsRequired();
            entity.Property(u => u.PinHash).HasMaxLength(64).IsRequired();
            entity.Property(u => u.PinSalt).HasMaxLength(64).IsRequired();
            entity.HasIndex(u => u.IsActive);
        });

        modelBuilder.Entity<Category>(entity =>
        {
            entity.HasKey(c => c.Id);
            entity.Property(c => c.Name).HasMaxLength(64).IsRequired();
            entity.Property(c => c.ColorHex).HasMaxLength(16);
            entity.HasIndex(c => c.DisplayOrder);
        });

        modelBuilder.Entity<Product>(entity =>
        {
            entity.HasKey(p => p.Id);
            entity.Property(p => p.Name).HasMaxLength(100).IsRequired();
            entity.Property(p => p.CategoryId).HasMaxLength(32).IsRequired();
            entity.Property(p => p.ColorHex).HasMaxLength(16);
            entity.Property(p => p.TaxRatePercent).HasPrecision(5, 2);

            entity.Property(p => p.Price)
                  .HasConversion(
                      m => m.AmountInCents,
                      cents => new Money(cents, "EUR")
                  );

            entity.Property(p => p.Cost)
                  .HasConversion(
                      m => m.HasValue ? (long?)m.Value.AmountInCents : null,
                      cents => cents.HasValue ? new Money(cents.Value, "EUR") : null
                  );
        });

        modelBuilder.Entity<Reservation>(entity =>
        {
            entity.HasKey(r => r.Id);
            entity.Property(r => r.GuestName).HasMaxLength(100).IsRequired();
            entity.Property(r => r.TableNumber).HasMaxLength(16);
            entity.Property(r => r.Note).HasMaxLength(500);
            entity.Property(r => r.Phone).HasMaxLength(20);
            entity.HasIndex(r => r.StartsAtUtc);
        });

        modelBuilder.Entity<Ingredient>(entity =>
        {
            entity.HasKey(i => i.Id);
            entity.Property(i => i.Name).HasMaxLength(100).IsRequired();
            entity.Property(i => i.Unit).HasMaxLength(8).IsRequired();
        });

        modelBuilder.Entity<RecipeLine>(entity =>
        {
            entity.HasKey(l => l.Id);
            entity.Property(l => l.OwnerKind).HasMaxLength(16).IsRequired();
            entity.HasIndex(l => new { l.OwnerKind, l.OwnerId, l.IngredientId }).IsUnique();
            entity.HasIndex(l => l.IngredientId);
        });

        modelBuilder.Entity<StockMovement>(entity =>
        {
            entity.HasKey(m => m.Id);
            entity.Property(m => m.Kind).HasMaxLength(16).IsRequired();
            entity.Property(m => m.Note).HasMaxLength(500);
            entity.HasIndex(m => m.IngredientId);
            entity.HasIndex(m => m.OrderId);
        });

        modelBuilder.Entity<ModifierOptionConsumption>(entity =>
        {
            entity.HasKey(c => c.Id);
            entity.HasIndex(c => new { c.OptionId, c.IngredientId }).IsUnique();
        });

        modelBuilder.Entity<CashSession>(entity =>
        {
            entity.HasKey(c => c.Id);
            entity.Property(c => c.TerminalId).HasMaxLength(32).IsRequired();
            entity.HasIndex(c => c.TerminalId);
        });

        modelBuilder.Entity<CashMovement>(entity =>
        {
            entity.HasKey(m => m.Id);
            entity.Property(m => m.Kind).HasMaxLength(8).IsRequired();
            entity.Property(m => m.Reason).HasMaxLength(200).IsRequired();
            entity.HasIndex(m => m.SessionId);
        });

        modelBuilder.Entity<CashCount>(entity =>
        {
            entity.HasKey(c => c.Id);
            entity.HasIndex(c => c.SessionId).IsUnique();
            entity.Property(c => c.VarianceNote).HasMaxLength(500);
        });

        modelBuilder.Entity<AlertRule>(entity => entity.HasKey(r => r.Type));

        modelBuilder.Entity<Alert>(entity =>
        {
            entity.HasKey(a => a.Id);
            entity.Property(a => a.RuleType).HasMaxLength(32).IsRequired();
            entity.Property(a => a.DedupeKey).HasMaxLength(200).IsRequired();
            entity.HasIndex(a => a.DedupeKey).IsUnique();
            entity.Property(a => a.ResolutionNote).HasMaxLength(500);
        });

        modelBuilder.Entity<TaxRate>(entity =>
        {
            entity.HasKey(t => t.Id);
            entity.Property(t => t.Code).HasMaxLength(16).IsRequired();
            entity.Property(t => t.Description).HasMaxLength(128).IsRequired();
            entity.Property(t => t.RatePercent).HasPrecision(5, 2);
        });

        modelBuilder.Entity<DiningTable>(entity =>
        {
            entity.HasKey(d => d.TableNumber);
            entity.Property(d => d.TableNumber).HasMaxLength(16).IsRequired();
            entity.Property(d => d.AssignedWaiterName).HasMaxLength(64);
        });

        modelBuilder.Entity<ProductModifierGroup>(entity =>
        {
            entity.HasKey(g => g.Id);
            entity.Property(g => g.GroupName).HasMaxLength(64).IsRequired();
            entity.HasMany(g => g.Options).WithOne().HasForeignKey(o => o.GroupId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<ProductModifierOption>(entity =>
        {
            entity.HasKey(o => o.Id);
            entity.Property(o => o.Name).HasMaxLength(64).IsRequired();
            entity.Property(o => o.ExtraPrice)
                  .HasConversion(
                      m => m.AmountInCents,
                      cents => new Money(cents, "EUR")
                  );
        });

        modelBuilder.Entity<KitchenTicket>(entity =>
        {
            entity.HasKey(k => k.Id);
            entity.Property(k => k.TableNumber).HasMaxLength(16).IsRequired();
            entity.Property(k => k.StationId).HasMaxLength(32).IsRequired();
            entity.HasMany(k => k.Items).WithOne().HasForeignKey(i => i.TicketId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<KitchenTicketItem>(entity =>
        {
            entity.HasKey(i => i.Id);
            entity.Property(i => i.ProductName).HasMaxLength(100).IsRequired();
        });

        modelBuilder.Entity<FiscalReceipt>(entity =>
        {
            entity.HasKey(f => f.Id);
            entity.Property(f => f.TerminalId).HasMaxLength(16).IsRequired();
            entity.Property(f => f.ReceiptNumber).HasMaxLength(32).IsRequired();
            entity.Property(f => f.PreviousSignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(f => f.SignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(f => f.TotalTtcAmount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(f => f.TotalHtAmount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.HasMany(f => f.Tenders).WithOne().HasForeignKey(t => t.FiscalReceiptId).OnDelete(DeleteBehavior.Cascade);
            entity.HasMany(f => f.Lines).WithOne().HasForeignKey(l => l.ReceiptId).OnDelete(DeleteBehavior.Cascade);
            entity.HasIndex(f => new { f.TerminalId, f.SequenceNumber }).IsUnique();
            entity.HasIndex(f => f.VoidedReceiptId);
        });

        modelBuilder.Entity<PaymentTender>(entity =>
        {
            entity.HasKey(t => t.Id);
            entity.Property(t => t.Amount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(t => t.Tendered)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(t => t.ChangeGiven)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
        });

        modelBuilder.Entity<DailyFiscalClosure>(entity =>
        {
            entity.HasKey(c => c.Id);
            entity.Property(c => c.TerminalId).HasMaxLength(16).IsRequired();
            entity.Property(c => c.PreviousSignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(c => c.SignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(c => c.TotalSalesTtc)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(c => c.TotalSalesHt)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.HasIndex(c => new { c.TerminalId, c.ClosureSequence }).IsUnique();
        });

        modelBuilder.Entity<TransactionJournalEntry>(entity =>
        {
            entity.HasKey(j => j.Id);
            entity.Property(j => j.TerminalId).HasMaxLength(16);
            entity.Property(j => j.EventType).HasMaxLength(64).IsRequired();
            entity.Property(j => j.PreviousHash).HasMaxLength(64);
            entity.Property(j => j.EntryHash).HasMaxLength(64).IsRequired();
            entity.HasIndex(j => j.ChainSequence).IsUnique();
        });

        modelBuilder.Entity<Order>(entity =>
        {
            entity.HasKey(o => o.Id);
            entity.Property(o => o.TableNumber).HasMaxLength(16).IsRequired();
            entity.Property(o => o.PickupNumber).HasMaxLength(16);
            entity.Property(o => o.PickupBuzzer).HasMaxLength(16);
            entity.Property(o => o.TipAmount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.HasMany(o => o.Items).WithOne().HasForeignKey(i => i.OrderId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<OrderItem>(entity =>
        {
            entity.HasKey(i => i.Id);
            entity.Property(i => i.ProductName).HasMaxLength(100).IsRequired();
            entity.Property(i => i.TaxRatePercent).HasPrecision(5, 2);
            entity.Property(i => i.TaxRateTakeawayPercent).HasPrecision(5, 2);

            entity.Property(i => i.UnitPrice)
                  .HasConversion(
                      m => m.AmountInCents,
                      cents => new Money(cents, "EUR")
                  );

            entity.Property(i => i.ModifiersPriceExtra)
                  .HasConversion(
                      m => m.AmountInCents,
                      cents => new Money(cents, "EUR")
                  );

            entity.Property(i => i.OriginalUnitPrice)
                  .HasConversion(
                      m => m.HasValue ? (long?)m.Value.AmountInCents : null,
                      cents => cents.HasValue ? new Money(cents.Value, "EUR") : null
                  );
        });

        modelBuilder.Entity<HappyHourSchedule>(entity =>
        {
            entity.HasKey(s => s.Id);
            entity.Property(s => s.Name).HasMaxLength(100).IsRequired();
            entity.Property(s => s.DaysOfWeek)
                  .HasConversion(
                      d => string.Join(',', d.Select(x => ((int)x).ToString(System.Globalization.CultureInfo.InvariantCulture))),
                      s => string.IsNullOrEmpty(s) ? new List<DayOfWeek>() : s.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(x => (DayOfWeek)int.Parse(x, System.Globalization.CultureInfo.InvariantCulture)).ToList()
                  );
            entity.HasMany(s => s.PriceRules).WithOne().HasForeignKey(r => r.ScheduleId).OnDelete(DeleteBehavior.Cascade);
        });

        modelBuilder.Entity<HappyHourPriceRule>(entity =>
        {
            entity.HasKey(r => r.Id);
            entity.Property(r => r.TargetName).HasMaxLength(100);
            entity.Property(r => r.DiscountPercent).HasPrecision(5, 2);
            entity.Property(r => r.FixedPrice)
                  .HasConversion(
                      m => m.HasValue ? (long?)m.Value.AmountInCents : null,
                      cents => cents.HasValue ? new Money(cents.Value, "EUR") : null
                  );
        });

        modelBuilder.Entity<HappyHourOverrideSession>(entity =>
        {
            entity.HasKey(o => o.Id);
            entity.Property(o => o.TerminalId).HasMaxLength(32).IsRequired();
            entity.Property(o => o.OperatorName).HasMaxLength(64).IsRequired();
            entity.Property(o => o.Reason).HasMaxLength(256).IsRequired();
            entity.HasIndex(o => new { o.TerminalId, o.IsActive });
        });

        modelBuilder.Entity<HotelRoomResident>(entity =>
        {
            entity.HasKey(h => h.Id);
            entity.Property(h => h.RoomNumber).HasMaxLength(16).IsRequired();
            entity.Property(h => h.GuestName).HasMaxLength(100).IsRequired();
            entity.HasIndex(h => h.RoomNumber);
        });

        modelBuilder.Entity<RoomFolioCharge>(entity =>
        {
            entity.HasKey(r => r.Id);
            entity.Property(r => r.RoomNumber).HasMaxLength(16).IsRequired();
            entity.Property(r => r.GuestName).HasMaxLength(100).IsRequired();
            entity.Property(r => r.Amount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(r => r.TipAmount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
        });

        modelBuilder.Entity<TableTransferLog>(entity =>
        {
            entity.HasKey(l => l.Id);
            entity.Property(l => l.SourceTableNumber).HasMaxLength(16).IsRequired();
            entity.Property(l => l.TargetTableNumber).HasMaxLength(16).IsRequired();
        });

        modelBuilder.Entity<OrderDiscountAudit>(entity =>
        {
            entity.HasKey(a => a.Id);
            entity.Property(a => a.Reason).HasMaxLength(256).IsRequired();
            entity.Property(a => a.AmountSaved)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
        });

        modelBuilder.Entity<OrderLineVoid>(entity =>
        {
            entity.HasKey(v => v.Id);
            entity.Property(v => v.UnitPrice)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(v => v.Reason).HasMaxLength(OrderLineVoid.MaxReasonLength).IsRequired();
            entity.HasIndex(v => v.OrderId);
        });

        modelBuilder.Entity<OrderLineVoidRequest>(entity =>
        {
            entity.HasKey(r => r.IdempotencyKey);
            entity.Property(r => r.ReasonHash).HasMaxLength(64).IsRequired();
            entity.HasIndex(r => r.CreatedAtUtc);
        });

        modelBuilder.Entity<IdempotentRequest>(entity =>
        {
            entity.HasKey(r => r.IdempotencyKey);
            entity.Property(r => r.RequestHash).HasMaxLength(64).IsRequired();
            entity.HasIndex(r => r.CreatedAtUtc);
        });

        modelBuilder.Entity<HeldOrder>(entity =>
        {
            entity.HasKey(h => h.Id);
            entity.Property(h => h.TerminalId).HasMaxLength(16).IsRequired();
            entity.Property(h => h.CustomerLabel).HasMaxLength(64);
            entity.Property(h => h.TotalTtc)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.HasIndex(h => new { h.TerminalId, h.IsRecalled, h.IsVoided });
        });

        modelBuilder.Entity<PrintJob>(entity =>
        {
            entity.HasKey(j => j.Id);
            entity.HasIndex(j => new { j.Status, j.NextAttemptAtUtc });
            entity.HasIndex(j => j.DuplicateOfDocumentId);
        });

        modelBuilder.Entity<Device>(entity =>
        {
            entity.HasKey(d => d.Id);
            entity.Property(d => d.Name).HasMaxLength(64).IsRequired();
            entity.Property(d => d.TerminalId).HasMaxLength(16).IsRequired();
            entity.Property(d => d.TokenHash).HasMaxLength(64).IsRequired();
            entity.HasIndex(d => d.TerminalId).IsUnique();
            entity.HasIndex(d => d.TokenHash).IsUnique();
        });

        modelBuilder.Entity<DevicePairingCode>(entity =>
        {
            entity.HasKey(p => p.Id);
            entity.Property(p => p.CodeHash).HasMaxLength(64).IsRequired();
            entity.Property(p => p.Name).HasMaxLength(64).IsRequired();
            entity.HasIndex(p => p.CodeHash);
        });

        modelBuilder.Entity<CustomerCreditVoucher>(entity =>
        {
            entity.HasKey(c => c.Id);
            entity.Property(c => c.VoucherCode).HasMaxLength(32).IsRequired();
            entity.Property(c => c.TerminalId).HasMaxLength(16).IsRequired();
            entity.Property(c => c.Amount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.HasIndex(c => c.VoucherCode).IsUnique();
        });

        modelBuilder.Entity<RestaurantSettings>(entity =>
        {
            entity.HasKey(e => e.Id);
            entity.Property(e => e.Id).ValueGeneratedNever();
            entity.Property(e => e.ReceiptLanguage).HasMaxLength(8).IsRequired();
        });

        modelBuilder.Entity<FiscalPeriodClosure>(entity =>
        {
            entity.HasKey(e => e.Id);
            entity.Property(e => e.TerminalId).HasMaxLength(16).IsRequired();
            entity.Property(e => e.PeriodKey).HasMaxLength(32).IsRequired();
            entity.Property(e => e.PreviousSignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(e => e.SignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(e => e.TotalTtcAmount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.Property(e => e.TotalHtAmount)
                  .HasConversion(m => m.AmountInCents, cents => new Money(cents, "EUR"));
            entity.HasIndex(e => new { e.TerminalId, e.PeriodType, e.PeriodKey }).IsUnique();
        });

        modelBuilder.Entity<FiscalArchive>(entity =>
        {
            entity.ToTable("FiscalArchives");
            entity.HasKey(e => e.Id);
            entity.Property(e => e.PeriodKey).HasMaxLength(32).IsRequired();
            entity.Property(e => e.FileName).HasMaxLength(255).IsRequired();
            entity.Property(e => e.FileSha256).HasMaxLength(64).IsRequired();
            entity.Property(e => e.PreviousSignatureHash).HasMaxLength(64).IsRequired();
            entity.Property(e => e.SignatureHash).HasMaxLength(64).IsRequired();
            entity.HasIndex(e => e.PeriodClosureId).IsUnique();
            entity.HasIndex(e => e.ArchiveSequence).IsUnique();
        });
    }
}
