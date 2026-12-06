public with sharing class ArchiveBatch implements Database.Batchable<Archive_Configuration__c>, Database.AllowsCallouts {
    private String namedCredentialName;

    public ArchiveBatch() {
        this.namedCredentialName = ArchiveService.getDefaultNamedCredential();
    }

    public ArchiveBatch(String namedCredentialName) {
        this.namedCredentialName = namedCredentialName;
    }

    public Iterable<Archive_Configuration__c> start(Database.BatchableContext bc) {
        return [
            SELECT Id, Name, Object_Name__c, Archive_Frequency__c, Archive_Children__c,
                   Has_Documents__c, First_Archive_Date__c, Last_Archive_Date__c, Field_Set_Name__c
            FROM Archive_Configuration__c
            WHERE Is_Parent__c = true AND Object_Name__c != null
            WITH USER_MODE
        ];
    }

    public void execute(Database.BatchableContext bc, List<Archive_Configuration__c> scope) {
        if (String.isBlank(namedCredentialName)) {
            System.debug('ArchiveBatch skipped because no Named Credential is configured.');
            return;
        }

        List<Archive_Configuration__c> updates = new List<Archive_Configuration__c>();

        // Load all child configurations for this scope in one query (not one per parent).
        Set<String> parentNames = new Set<String>();
        for (Archive_Configuration__c parentConfig : scope) {
            parentNames.add(parentConfig.Object_Name__c);
        }
        Map<String, List<Archive_Configuration__c>> childrenByParent = new Map<String, List<Archive_Configuration__c>>();
        for (Archive_Configuration__c child : [
            SELECT Object_Name__c, Parent_Object__c
            FROM Archive_Configuration__c
            WHERE Parent_Object__c IN :parentNames AND Is_Parent__c = false
            WITH USER_MODE
        ]) {
            if (!childrenByParent.containsKey(child.Parent_Object__c)) {
                childrenByParent.put(child.Parent_Object__c, new List<Archive_Configuration__c>());
            }
            childrenByParent.get(child.Parent_Object__c).add(child);
        }

        for (Archive_Configuration__c parentConfig : scope) {
            try {
                List<Archive_Configuration__c> childConfigs = new List<Archive_Configuration__c>();
                if (parentConfig.Archive_Children__c) {
                    if (childrenByParent.containsKey(parentConfig.Object_Name__c)) {
                        childConfigs = childrenByParent.get(parentConfig.Object_Name__c);
                    }
                }

                List<String> childObjectNames = new List<String>();
                for (Archive_Configuration__c childConfig : childConfigs) {
                    childObjectNames.add(childConfig.Object_Name__c);
                }

                String payload = ArchiveService.buildArchiveJobPayload(parentConfig, childObjectNames);
                HttpResponse response = ArchiveService.sendArchiveJobRequest(namedCredentialName, payload);

                if (response.getStatusCode() >= 200 && response.getStatusCode() < 300) {
                    parentConfig.Last_Archive_Date__c = System.now();
                    updates.add(parentConfig);
                } else {
                    System.debug('Archive push failed for ' + parentConfig.Object_Name__c + ' with status ' + response.getStatusCode());
                }
            } catch (Exception e) {
                System.debug('Archive push exception for ' + parentConfig.Object_Name__c + ': ' + e.getMessage());
            }
        }

        if (!updates.isEmpty()) {
            update as user updates;
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug('ArchiveBatch finished.');
    }
}
