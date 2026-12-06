@isTest
private class AccessControlTest {
    @isTest
    static void adminPassesChecks() {
        // Test context runs as an admin with Modify All Data.
        System.assertEquals(true, AccessControl.isAdmin());
        System.assertEquals(true, AccessControl.isUser());
        AccessControl.requireAdmin();
        AccessControl.requireUser();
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
            System.assertEquals(false, AccessControl.isAdmin());
            Boolean blocked = false;
            try {
                AccessControl.requireAdmin();
            } catch (AuraHandledException e) {
                blocked = true;
            }
            System.assertEquals(true, blocked, 'Standard user must not pass the admin check');
        }
    }
}
