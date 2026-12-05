using System.Text.Json;

namespace RestaurantPos.Domain.ValueObjects;

/// <summary>En-tête d'un reçu tel qu'imprimé à l'encaissement. L'ordre des propriétés fait partie du texte signé.</summary>
public sealed record ReceiptContext(
    string TableNumber, int Destination, string OperatorName, string CompanyName, string AddressLines, string Siret, string VatNumber,
    string SoftwareVersion, string CertificateNumber)
{
    private static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    public string ToJson() => JsonSerializer.Serialize(this, Options);
}
