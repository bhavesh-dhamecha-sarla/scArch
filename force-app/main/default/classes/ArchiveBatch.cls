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
                   Has_Documents__c, First_Archive_Date__c, Last_Archive_Date__c, Field_Set_Name__c,
                   Master_Related_Objects__c, Lookup_Related_Objects__c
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

        for (Archive_Configuration__c parentConfig : scope) {
            try {
                if (parentConfig.First_Archive_Date__c == null || String.isBlank(parentConfig.Archive_Frequency__c)) {
                    System.debug(LoggingLevel.ERROR, 'Archive push skipped for ' + parentConfig.Object_Name__c + ': first archive date and frequency are required.');
                    continue;
                }
                // Same request format as Quick Schedule.
                String payload = ArchiveService.buildArchiveJobPayloadFromConfig(parentConfig, 'sf-batch-');
                HttpResponse response = ArchiveService.sendDescribeDrivenArchiveJob(namedCredentialName, payload);

                if (ArchiveService.isJobAccepted(response)) {
                    parentConfig.Last_Archive_Date__c = System.now();
                    updates.add(parentConfig);
                } else {
                    System.debug(LoggingLevel.ERROR, 'Archive push rejected for ' + parentConfig.Object_Name__c + ' (' + ArchiveService.getServerMessage(response) + ')');
                }
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Archive push exception for ' + parentConfig.Object_Name__c + ': ' + e.getMessage());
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
