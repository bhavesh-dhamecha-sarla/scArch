/**
 * Test helper: a System Administrator user with the packaged Admin permission set.
 *
 * In a clean org (such as the package build org or a customer org) field-level access to
 * scArch objects comes only from the permission set, and a permission set assignment only
 * takes effect inside System.runAs(). Tests that exercise user-mode code run as this user.
 */
@IsTest
public class TestUsers {
    private static User adminUser;

    public static User admin() {
        if (adminUser != null) {
            return adminUser;
        }
        Profile sysAdmin = [SELECT Id FROM Profile WHERE PermissionsModifyAllData = true AND UserType = 'Standard' ORDER BY CreatedDate LIMIT 1];
        String unique = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            Alias = 'scaadm',
            Email = 'scarch.admin.' + unique + '@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'scArch Test Admin',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = sysAdmin.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            UserName = 'scarch.admin.' + unique + '@example.com'
        );
        insert u;

        String namespace = TestUsers.class.getName().contains('.')
            ? TestUsers.class.getName().substringBefore('.')
            : null;
        List<PermissionSet> adminSets = [
            SELECT Id FROM PermissionSet WHERE Name = 'Admin' AND NamespacePrefix = :namespace LIMIT 1
        ];
        if (!adminSets.isEmpty()) {
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = adminSets[0].Id);
        }
        adminUser = u;
        return adminUser;
    }
}
