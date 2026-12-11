using FluentAssertions;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;

namespace RestaurantPos.Api.Tests;

/// Le dépôt est public : hors Development/Testing, l'API refuse un secret JWT publié, court ou absent, et n'amorce jamais les PIN de démo.
public class ProductionStartupGuardTests
{
    [Theory]
    [InlineData(null)]
    [InlineData("  ")]
    [InlineData("trop-court-31-octets-0123456789")]
    [InlineData("SuperSecretKeyForRestaurantPosSystemThatIsAtLeast32BytesLong!")]
    [InlineData("SuperSecretKeyForPOSRestaurant2026SecureDevKey!")]
    [InlineData("ProdSecretKeyForRestaurantPosSystem2026AtLeast32BytesLong!")]
    [InlineData("CiContractTestsSecretKey_AtLeast32BytesLong!")]
    public void Unsafe_jwt_secrets_are_rejected(string? secret)
    {
        Program.JwtSecretProblem(secret).Should().NotBeNull();
    }

    [Fact]
    public void A_private_secret_of_32_bytes_is_accepted()
    {
        Program.JwtSecretProblem("7f3c9a1e5b2d8f4c6a0e9b3d7f1c5a2e").Should().BeNull();
    }

    [Theory]
    [InlineData("Development", true)]
    [InlineData("Testing", true)]
    [InlineData("Production", false)]
    [InlineData("Staging", false)]
    public void Demo_data_is_seeded_only_in_development_and_testing(string env, bool expected)
    {
        var host = new Microsoft.Extensions.Hosting.Internal.HostingEnvironment { EnvironmentName = env };
        Program.ShouldSeedDemoData(host).Should().Be(expected);
    }

    [Theory]
    [InlineData("SuperSecretKeyForRestaurantPosSystemThatIsAtLeast32BytesLong!")]
    [InlineData("court")]
    public void Production_refuses_to_start_with_an_unsafe_secret(string secret)
    {
        using var factory = new WebApplicationFactory<Program>().WithWebHostBuilder(b =>
        {
            b.UseEnvironment("Production");
            b.UseSetting("Jwt:Secret", secret);
            b.UseSetting("ConnectionStrings:DefaultConnection", $"Data Source={Path.Combine(Path.GetTempPath(), $"pos-guard-{Guid.NewGuid():N}.db")}");
        });

        var start = () => factory.CreateClient();

        start.Should().Throw<InvalidOperationException>().WithMessage("*Jwt:Secret*");
    }
}
