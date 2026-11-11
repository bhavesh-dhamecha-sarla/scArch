/**
 * Central permission checks for scArch entry points.
 *
 * - scArch_Admin: can configure scArch, register the org and schedule archive jobs.
 * - scArch_User:  can view archived data.
 *
 * Both custom permissions are granted through the packaged permission sets.
 * Users with Modify All Data (system administrators) always pass, so the app
 * can be set up right after install, before permission sets are assigned.
 */
public with sharing class ScArchSecurity {
    public static final String ADMIN_PERMISSION = 'scArch_Admin';
    public static final String USER_PERMISSION = 'scArch_User';

    public static Boolean isAdmin() {
        return FeatureManagement.checkPermission(ADMIN_PERMISSION) || hasModifyAllData();
    }

    public static Boolean isUser() {
        return isAdmin() || FeatureManagement.checkPermission(USER_PERMISSION);
    }

    public static void requireAdmin() {
        if (!isAdmin()) {
            throw new AuraHandledException('You need the scArch Admin permission set to perform this action.');
        }
    }

    public static void requireUser() {
        if (!isUser()) {
            throw new AuraHandledException('You need the scArch User permission set to view archived data.');
        }
    }

    private static Boolean modifyAllDataCache;

    private static Boolean hasModifyAllData() {
        if (modifyAllDataCache == null) {
            List<UserPermissionAccess> access = [SELECT PermissionsModifyAllData FROM UserPermissionAccess LIMIT 1];
            modifyAllDataCache = !access.isEmpty() && access[0].PermissionsModifyAllData == true;
        }
        return modifyAllDataCache;
    }
}
