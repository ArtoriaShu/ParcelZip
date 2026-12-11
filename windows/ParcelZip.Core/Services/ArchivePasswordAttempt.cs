using ParcelZip.Core.Models;

namespace ParcelZip.Core.Services;

/// <summary>Use the successful submission's result without running the archive operation again.</summary>
public static class ArchivePasswordAttempt
{
    public static bool IsPasswordError(ArchiveEngineException error) =>
        error.Kind is ArchiveEngineErrorKind.PasswordRequired or ArchiveEngineErrorKind.WrongPassword;

    public static async Task<(T Result, string Password)> RunAsync<T>(
        Func<string, CancellationToken, Task<T>> operation,
        Func<Func<string, CancellationToken, Task>, Task<string?>> prompt)
    {
        Task<T>? completedAttempt = null;
        async Task<T> RunOperationAsync(string password, CancellationToken token) =>
            await operation(password, token);

        var password = await prompt(async (candidate, token) =>
        {
            var attempt = RunOperationAsync(candidate, token);
            try { await attempt; }
            catch (ArchiveEngineException error) when (!IsPasswordError(error) && error.Kind != ArchiveEngineErrorKind.Cancelled)
            {
                // Let the caller present archive or I/O failures through its normal error path.
            }
            catch (Exception error) when (error is not ArchiveEngineException and not OperationCanceledException) { }
            completedAttempt = attempt;
        });
        if (password is null || completedAttempt is null) throw ArchiveEngineException.Cancelled();
        return (await completedAttempt, password);
    }
}
