@{
    Severity     = 'Error', 'Warning'
    ExcludeRules = @(
        'PSReviewUnusedParameter'                # misses parameters used inside a script block
        'PSUseDeclaredVarsMoreThanAssignments'   # misses variables set in BeforeAll and used in a test
        'PSUseBOMForUnicodeEncodedFile'          # PowerShell 7 reads UTF-8 without a mark
    )
}
