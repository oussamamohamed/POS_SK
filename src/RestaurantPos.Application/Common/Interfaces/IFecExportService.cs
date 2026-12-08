using System;
using System.Threading;
using System.Threading.Tasks;
using RestaurantPos.Application.DTOs;

namespace RestaurantPos.Application.Common.Interfaces;

public interface IFecExportService
{
    Task<FecExportResult> GenerateFecAsync(FecExportRequest request, CancellationToken cancellationToken = default);

    /// <summary>Ventes en écritures CSV, une par jour local ; jours inclus.</summary>
    Task<FecExportResult> GenerateSalesCsvAsync(DateOnly firstDay, DateOnly lastDay, CancellationToken cancellationToken = default);
}
