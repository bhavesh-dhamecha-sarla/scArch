@isTest
private class ScArchSecurityTest {
    @isTest
    static void adminPassesChecks() {
        // Test context runs as an admin with Modify All Data.
        System.assertEquals(true, ScArchSecurity.isAdmin());
        System.assertEquals(true, ScArchSecurity.isUser());
        ScArchSecurity.requireAdmin();
        ScArchSecurity.requireUser();
    }

    @isTest
    static void userWithoutPermissionIsBlocked() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = 'scarcht',
            Email = 'scarch.test@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'Tester',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = p.Id,
            TimeZoneSidKey = 'Asia/Kolkata',
            UserName = 'scarch.test.' + Crypto.getRandomInteger() + '@example.com'
        );
        insert u;

        System.runAs(u) {
            System.assertEquals(false, ScArchSecurity.isAdmin());
            Boolean blocked = false;
            try {
                ScArchSecurity.requireAdmin();
            } catch (AuraHandledException e) {
                blocked = true;
            }
            System.assertEquals(true, blocked, 'Standard user must not pass the admin check');
        }
    }
}
