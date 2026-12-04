using System.Reflection;
using System.Text.Json.Serialization;
using InvestCase.API.Data;
using Microsoft.EntityFrameworkCore;

public class Program
{
    public static void Main(string[] args)
    {
        var builder = WebApplication.CreateBuilder(args);
        const string FrontendCorsPolicy = "Frontend";

        builder.Services.AddControllers().AddJsonOptions(options =>
        {
            options.JsonSerializerOptions.ReferenceHandler = ReferenceHandler.IgnoreCycles;
        });

        builder.Services.AddEndpointsApiExplorer();
        builder.Services.AddSwaggerGen(options =>
        {
            options.SwaggerDoc("v1", new()
            {
                Title = "InvestCase API",
                Version = "v1",
                Description = "Back-end API for InvestCase."
            });

            var xmlFile = $"{Assembly.GetExecutingAssembly().GetName().Name}.xml";
            var xmlPath = Path.Combine(AppContext.BaseDirectory, xmlFile);
            if (File.Exists(xmlPath))
                options.IncludeXmlComments(xmlPath);
        });

        var connectionString = builder.Configuration.GetConnectionString("DefaultConnection")
            ?? throw new InvalidOperationException("Connection string 'DefaultConnection' was not found.");

        builder.Services.AddDbContext<AppDbContext>(options => options.UseNpgsql(connectionString));

        builder.Services.AddCors(options =>
        {
            options.AddPolicy(FrontendCorsPolicy, policy =>
            {
                // Front-end addresses allowed to call the API (Cors:AllowedOrigins in appsettings).
                // On the EC2 server the front-end and the API share the same address, so CORS is not needed there.
                var allowedOrigins = builder.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>()
                    ?? ["http://localhost:5173", "http://127.0.0.1:5173"];
                policy.WithOrigins(allowedOrigins)
                    .AllowAnyHeader()
                    .AllowAnyMethod();
            });
        });

        var app = builder.Build();

        // Each feature is on in Development and can be turned on elsewhere through configuration,
        // e.g. the environment variables Database__ApplyMigrationsOnStartup=true on the EC2 server.
        var isDevelopment = app.Environment.IsDevelopment();
        var applyMigrations = app.Configuration.GetValue("Database:ApplyMigrationsOnStartup", isDevelopment);
        var seedDemoData = app.Configuration.GetValue("Database:SeedDemoData", isDevelopment);
        var swaggerEnabled = app.Configuration.GetValue("Swagger:Enabled", isDevelopment);

        if (applyMigrations || seedDemoData)
        {
            using var scope = app.Services.CreateScope();
            try
            {
                var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
                // Creates/updates the PostgreSQL tables from the EF Core migrations (Migrations folder).
                if (applyMigrations) db.Database.Migrate();
                // Demo accounts used by the front-end login screens (only when the database is empty).
                if (seedDemoData) DbSeeder.Seed(db);
            }
            catch (Exception ex)
            {
                app.Logger.LogError(ex, "Could not apply database migrations or seed data. Check the connection string and whether PostgreSQL is running.");
            }
        }

        if (swaggerEnabled)
        {
            app.UseSwagger();
            app.UseSwaggerUI();
        }

        app.UseCors(FrontendCorsPolicy);
        app.MapControllers();
        app.Run();
    }
}
